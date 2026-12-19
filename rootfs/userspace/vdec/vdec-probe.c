// SPDX-License-Identifier: GPL-2.0
/*
 * Stateless H.264 probe for the MT6735 VDEC m2m node.
 *
 *   vdec-probe [options] [dev] [stream.h264]
 *
 * Options:
 *   -p, --parse-only   parse the stream and print slice/DPB plan, no device
 *   -a, --all-aus      submit every access unit (default: first AU only)
 *       --frames N     decode the first N AUs (default 1)
 *       --dump-prefix P  write <P><i>.nv12 per decoded frame
 *       --request      drive the node through the media Request API
 *       --selftest     run the RBSP/EPB mapping selftest and exit
 *
 * Without a stream argument it walks the V4L2 surface (QUERYCAP/ENUM/G/S_FMT,
 * S_EXT_CTRLS with synthetic parameters, REQBUFS, QBUF, STREAMON, DQBUF).
 *
 * With a stream it parses the annex-B SPS/PPS, fills the stateless controls
 * from the real bitstream (SPS, PPS, DECODE_PARAMS and SLICE_PARAMS), copies
 * one access unit into the OUTPUT buffer and runs it through the m2m job.
 *
 * The slice header parser follows H.264 7.3.3 and skips the composite
 * structures (ref_pic_list_modification, pred_weight_table,
 * dec_ref_pic_marking/MMCO, slice groups) so that header_bit_size -- the bit
 * offset from the first bit of the NAL header byte to slice_data() -- is
 * exact.  Emulation-prevention bytes are removed for parsing and accounted
 * for when converting the RBSP bit position back to a byte-stream offset
 * (the driver adds the 24-bit 00 00 01 prefix itself).
 */
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <unistd.h>

#include <linux/videodev2.h>
#include <linux/media.h>

#define NBUF 2
#define MAX_NALS 8192
#define MAX_AUS 1024

struct buffer {
	void *start;
	size_t len;
};

/* ---------------------------------------------------------------- bits --- */

struct br {
	const unsigned char *p;
	int bits;
	int pos;
};

static unsigned int br_u(struct br *b, int n)
{
	unsigned int v = 0;
	int i;

	for (i = 0; i < n; i++) {
		int byte = b->pos >> 3;
		int bit = 7 - (b->pos & 7);

		if (b->pos >= b->bits)
			return v;
		v = (v << 1) | ((b->p[byte] >> bit) & 1);
		b->pos++;
	}
	return v;
}

static unsigned int br_ue(struct br *b)
{
	int zeros = 0;

	while (b->pos < b->bits && !br_u(b, 1)) {
		zeros++;
		if (zeros > 31)
			return 0;
	}
	if (!zeros)
		return 0;
	return (1u << zeros) - 1 + br_u(b, zeros);
}

static int br_se(struct br *b)
{
	unsigned int v = br_ue(b);

	return (v & 1) ? (int)(v + 1) / 2 : -(int)(v / 2);
}

/*
 * Skip a scaling list.  We do not support custom matrices, but the bits still
 * have to be consumed so the fields after them stay aligned.
 */
static void skip_scaling_list(struct br *b, int size)
{
	int last = 8, next = 8, i;

	for (i = 0; i < size; i++) {
		if (next != 0)
			next = (last + br_se(b) + 256) % 256;
		last = (next == 0) ? last : next;
	}
}

/* strip emulation prevention bytes, then read bits */
static unsigned char *rbsp(const unsigned char *nal, int len, int *out_len)
{
	unsigned char *out = malloc(len + 1);
	int i, o = 0, zeros = 0;

	if (!out)
		return NULL;
	for (i = 0; i < len; i++) {
		if (zeros >= 2 && nal[i] == 3) {
			zeros = 0;
			continue;
		}
		out[o++] = nal[i];
		zeros = (nal[i] == 0) ? zeros + 1 : 0;
	}
	*out_len = o;
	return out;
}

/*
 * Map a bit position in the RBSP (EPB removed) back to the original byte
 * stream (EPB present).  The driver's barrel shifter consumes the raw stream,
 * so header_bit_size has to be expressed in raw bits.
 *
 * rbsp_bits is the number of RBSP bits consumed (slice header length inside
 * the RBSP payload).  EPBs are raw bytes with no RBSP counterpart; an EPB
 * that sits right after the last consumed byte must be counted too, because
 * slice_data() starts after it.
 */
static int rbsp_to_raw_bit(const unsigned char *raw, int raw_len, int rbsp_bits,
			   int *epb_before)
{
	int zeros = 0, raw_i = 0, emitted = 0, epb = 0;
	int k = rbsp_bits >> 3, b = rbsp_bits & 7;

	while (raw_i < raw_len && emitted < k) {
		if (zeros >= 2 && raw[raw_i] == 3) {
			zeros = 0;
			raw_i++;
			epb++;
			continue;
		}
		zeros = (raw[raw_i] == 0) ? zeros + 1 : 0;
		raw_i++;
		emitted++;
	}
	/*
	 * The k-th RBSP byte (and the partial byte when b != 0) is the next
	 * data byte, i.e. after any EPB that was inserted at this boundary.
	 */
	while (raw_i < raw_len && zeros >= 2 && raw[raw_i] == 3) {
		zeros = 0;
		raw_i++;
		epb++;
	}
	if (epb_before)
		*epb_before = epb;
	return raw_i * 8 + b;
}

/* ------------------------------------------------------------- stream --- */

struct nal {
	size_t start;	/* offset of the first start-code byte */
	size_t off;	/* offset of the NAL header byte */
	size_t len;	/* NAL length, header included, trailing zeros removed */
	int sc_len;	/* 3 or 4 */
	int type;
	int ref_idc;
};

struct au {
	int first_nal;
	int last_nal;
	int slice_nal;
	int nslices;
};

struct sps_info {
	struct v4l2_ctrl_h264_sps ctrl;
	int frame_mbs_only;
	int delta_pic_order_always_zero;
	int separate_colour_plane;
	int chroma_array_type;
	int log2_max_frame_num;
	int log2_max_poc_lsb;
	int pic_size_in_map_units;
	/*
	 * R148: H.264 frame cropping (7.3.2.1.1).  The stateless UAPI has no
	 * place for it (struct v4l2_ctrl_h264_sps stops at pic_height_in_map_units
	 * and flags), so the *client* is the one that knows the visible size and
	 * has to pass it to the driver through S_FMT(CAPTURE).  This is what
	 * turns a 1920x1088 coded picture into a 1920x1080 frame.
	 */
	int frame_cropping;
	unsigned int crop_left, crop_right, crop_top, crop_bottom;
	unsigned int coded_w, coded_h;	/* macroblock-aligned */
	unsigned int disp_w, disp_h;	/* after cropping */
};

struct pps_info {
	struct v4l2_ctrl_h264_pps ctrl;
	int entropy_coding_mode;
	int bottom_field_pic_order_in_frame_present;
	int weighted_pred;
	int weighted_bipred_idc;
	int deblocking_filter_control_present;
	int redundant_pic_cnt_present;
	int num_slice_groups_minus1;
	int slice_group_map_type;
	int slice_group_change_rate_minus1;
};

struct slice_info {
	struct v4l2_ctrl_h264_slice_params ctrl;
	int nal_ref_idc;
	int nal_type;
	int slice_type_raw;
	int slice_type_mod5;
	int pps_id;
	int frame_num;
	int field_pic;
	int bottom_field;
	int idr_pic_id;
	int poc_lsb;
	int dpoc_bottom;
	int dpoc0;
	int dpoc1;
	int redundant_pic_cnt;
	int direct_spatial;
	int override;
	int l0_active;
	int l1_active;
	int l0_mod;
	int l1_mod;
	int l0_mod_ops;
	int l1_mod_ops;
	int pred_weight;
	int luma_denom;
	int chroma_denom;
	int wp_l0_flags;
	int wp_l1_flags;
	int adaptive_marking;
	int mmco_ops;
	int no_output_prior;
	int long_term_ref;
	int cabac_init_idc;
	int slice_qp_delta;
	int slice_qs_delta;
	int sp_for_switch;
	int deblock_idc;
	int alpha;
	int beta;
	int slice_group_change_cycle;
	unsigned int header_bit_size;
	unsigned int rbsp_header_bits;
	int epb_before_header_end;
};

static struct nal g_nals[MAX_NALS];
static struct slice_info g_slices[MAX_NALS];
static unsigned char g_vcl[MAX_NALS];
static struct au g_aus[MAX_AUS];
static struct sps_info g_si;
static struct pps_info g_pi;

/* --------------------------------------------------------- dpb model --- */

/*
 * One decoded reference picture.  The driver keys its block-mode reference
 * frame by the timestamp of the frame's CAPTURE buffer, so the probe uses a
 * stable u64 timestamp (the frame index) and puts the same value into
 * decode_params.dpb[].reference_ts.
 *
 * slot is the index used in decode_params.dpb[] and in ref_pic_list*.index;
 * for < 16 frames slot == timestamp (frame index), matching the driver's
 * "reference_ts == frame index" contract.
 */
struct ref_frame {
	int slot;
	unsigned long long ts;	/* CAPTURE buffer timestamp == frame index */
	unsigned int frame_num;
	int poc;
	int nal_ref_idc;
};

static struct ref_frame g_refs[V4L2_H264_NUM_DPB_ENTRIES];
static int g_nrefs;

static void refs_clear(void)
{
	memset(g_refs, 0, sizeof(g_refs));
	g_nrefs = 0;
}

static int frame_poc(const struct slice_info *sl,
		     const struct v4l2_ctrl_h264_sps *sps)
{
	if (sps->pic_order_cnt_type == 0)
		return 2 * (int)sl->poc_lsb;
	if (sps->pic_order_cnt_type == 1)
		return 0;	/* not generated by the supported test streams */
	return 2 * (int)sl->frame_num;	/* POC type 2 */
}


static int find_nals(const unsigned char *d, size_t n)
{
	size_t i = 0;
	int cnt = 0;

	while (i + 3 < n) {
		size_t p, off, end, sc;
		int type, ref;

		if (d[i] || d[i + 1] || d[i + 2] != 1) {
			i++;
			continue;
		}
		/* a 4-byte start code has a leading zero at i-1 */
		if (i > 0 && d[i - 1] == 0) {
			sc = i - 1;
			off = i + 3;
		} else {
			sc = i;
			off = i + 3;
		}
		/* NAL ends at the next 00 00 01 (or EOF) */
		end = n;
		for (p = off; p + 3 <= n; p++) {
			if (!d[p] && !d[p + 1] && d[p + 2] == 1) {
				end = (p > off && d[p - 1] == 0) ? p - 1 : p;
				break;
			}
		}
		while (end > off && d[end - 1] == 0)
			end--;
		if (off >= end)
			break;
		if (cnt >= MAX_NALS)
			break;
		type = d[off] & 0x1f;
		ref = d[off] >> 5;
		g_nals[cnt].start = sc;
		g_nals[cnt].off = off;
		g_nals[cnt].len = end - off;
		g_nals[cnt].sc_len = (int)(off - sc);
		g_nals[cnt].type = type;
		g_nals[cnt].ref_idc = ref;
		cnt++;
		i = off;
	}
	return cnt;
}

/* --------------------------------------------------------------- parse --- */

static int parse_sps(const unsigned char *nal, int len, struct sps_info *si)
{
	struct v4l2_ctrl_h264_sps *s = &si->ctrl;
	int blen, i;
	unsigned char *b = rbsp(nal + 1, len - 1, &blen);
	struct br r = { b, blen * 8, 0 };

	if (!b)
		return -1;

	memset(si, 0, sizeof(*si));
	si->chroma_array_type = 1;
	s->profile_idc = br_u(&r, 8);
	s->constraint_set_flags = br_u(&r, 8);
	s->level_idc = br_u(&r, 8);
	s->seq_parameter_set_id = br_ue(&r);
	if (s->profile_idc == 100 || s->profile_idc == 110 ||
	    s->profile_idc == 122 || s->profile_idc == 244 ||
	    s->profile_idc == 44 || s->profile_idc == 83 ||
	    s->profile_idc == 86 || s->profile_idc == 118 ||
	    s->profile_idc == 128 || s->profile_idc == 138) {
		s->chroma_format_idc = br_ue(&r);
		if (s->chroma_format_idc == 3) {
			si->separate_colour_plane = br_u(&r, 1);
			if (si->separate_colour_plane)
				s->flags |= V4L2_H264_SPS_FLAG_SEPARATE_COLOUR_PLANE;
		}
		si->chroma_array_type = s->chroma_format_idc;
		if (si->separate_colour_plane)
			si->chroma_array_type = 0;
		s->bit_depth_luma_minus8 = br_ue(&r);
		s->bit_depth_chroma_minus8 = br_ue(&r);
		br_u(&r, 1);	/* qpprime_y_zero_transform_bypass */
		if (br_u(&r, 1)) {	/* seq_scaling_matrix_present */
			int n = (s->chroma_format_idc != 3) ? 8 : 12;

			for (i = 0; i < n; i++) {
				if (br_u(&r, 1)) {
					free(b);
					return -1; /* custom matrices unsupported */
				}
			}
		}
	} else {
		s->chroma_format_idc = 1;
	}
	s->log2_max_frame_num_minus4 = br_ue(&r);
	si->log2_max_frame_num = s->log2_max_frame_num_minus4 + 4;
	s->pic_order_cnt_type = br_ue(&r);
	if (s->pic_order_cnt_type == 0) {
		s->log2_max_pic_order_cnt_lsb_minus4 = br_ue(&r);
		si->log2_max_poc_lsb = s->log2_max_pic_order_cnt_lsb_minus4 + 4;
	} else if (s->pic_order_cnt_type == 1) {
		si->delta_pic_order_always_zero = br_u(&r, 1);
		if (si->delta_pic_order_always_zero)
			s->flags |= V4L2_H264_SPS_FLAG_DELTA_PIC_ORDER_ALWAYS_ZERO;
		s->offset_for_non_ref_pic = br_se(&r);
		s->offset_for_top_to_bottom_field = br_se(&r);
		s->num_ref_frames_in_pic_order_cnt_cycle = br_ue(&r);
		for (i = 0; i < (int)s->num_ref_frames_in_pic_order_cnt_cycle; i++)
			s->offset_for_ref_frame[i] = br_se(&r);
	}
	s->max_num_ref_frames = br_ue(&r);
	if (br_u(&r, 1))
		s->flags |= V4L2_H264_SPS_FLAG_GAPS_IN_FRAME_NUM_VALUE_ALLOWED;
	s->pic_width_in_mbs_minus1 = br_ue(&r);
	s->pic_height_in_map_units_minus1 = br_ue(&r);
	si->frame_mbs_only = br_u(&r, 1);
	if (si->frame_mbs_only)
		s->flags |= V4L2_H264_SPS_FLAG_FRAME_MBS_ONLY;
	else if (br_u(&r, 1))
		s->flags |= V4L2_H264_SPS_FLAG_MB_ADAPTIVE_FRAME_FIELD;
	if (br_u(&r, 1))
		s->flags |= V4L2_H264_SPS_FLAG_DIRECT_8X8_INFERENCE;
	si->pic_size_in_map_units =
		(s->pic_width_in_mbs_minus1 + 1) *
		(s->pic_height_in_map_units_minus1 + 1);

	/* frame_cropping_flag / offsets (H.264 7.3.2.1.1) */
	if (br_u(&r, 1)) {
		si->frame_cropping = 1;
		si->crop_left = br_ue(&r);
		si->crop_right = br_ue(&r);
		si->crop_top = br_ue(&r);
		si->crop_bottom = br_ue(&r);
	}
	si->coded_w = (s->pic_width_in_mbs_minus1 + 1) * 16;
	si->coded_h = (s->pic_height_in_map_units_minus1 + 1) * 16 *
		      (si->frame_mbs_only ? 1 : 2);
	si->disp_w = si->coded_w;
	si->disp_h = si->coded_h;
	if (si->frame_cropping) {
		/* 4:2:0 鈫?CropUnitX = 2, CropUnitY = 2 * (2 - frame_mbs_only) */
		unsigned int unit_y = 2 * (si->frame_mbs_only ? 1 : 2);

		si->disp_w -= (si->crop_left + si->crop_right) * 2;
		si->disp_h -= (si->crop_top + si->crop_bottom) * unit_y;
	}

	printf("SPS: profile=%u level=%u cfi=%u %ux%u log2fn=%u poc=%u log2poc=%u refframes=%u flags=0x%x\n",
	       s->profile_idc, s->level_idc, s->chroma_format_idc,
	       si->coded_w, si->coded_h,
	       s->log2_max_frame_num_minus4, s->pic_order_cnt_type,
	       s->log2_max_pic_order_cnt_lsb_minus4, s->max_num_ref_frames,
	       s->flags);
	printf("SPS: cropping=%d (l=%u r=%u t=%u b=%u) coded=%ux%u display=%ux%u\n",
	       si->frame_cropping, si->crop_left, si->crop_right,
	       si->crop_top, si->crop_bottom, si->coded_w, si->coded_h,
	       si->disp_w, si->disp_h);

	free(b);
	return 0;
}

static int high_profile(unsigned int profile)
{
	return profile == 100 || profile == 110 || profile == 122 ||
	       profile == 244 || profile == 44 || profile == 83 ||
	       profile == 86 || profile == 118 || profile == 128 ||
	       profile == 138;
}

static int parse_pps(const unsigned char *nal, int len, struct pps_info *pi,
		     unsigned int profile)
{
	struct v4l2_ctrl_h264_pps *p = &pi->ctrl;
	int blen, i;
	unsigned char *b = rbsp(nal + 1, len - 1, &blen);
	struct br r = { b, blen * 8, 0 };

	if (!b)
		return -1;

	memset(pi, 0, sizeof(*pi));
	p->pic_parameter_set_id = br_ue(&r);
	p->seq_parameter_set_id = br_ue(&r);
	pi->entropy_coding_mode = br_u(&r, 1);
	if (pi->entropy_coding_mode)
		p->flags |= V4L2_H264_PPS_FLAG_ENTROPY_CODING_MODE;
	pi->bottom_field_pic_order_in_frame_present = br_u(&r, 1);
	if (pi->bottom_field_pic_order_in_frame_present)
		p->flags |= V4L2_H264_PPS_FLAG_BOTTOM_FIELD_PIC_ORDER_IN_FRAME_PRESENT;
	p->num_slice_groups_minus1 = br_ue(&r);
	pi->num_slice_groups_minus1 = p->num_slice_groups_minus1;
	if (pi->num_slice_groups_minus1) {
		pi->slice_group_map_type = br_ue(&r);
		printf("PPS: WARNING slice groups present (num=%u type=%d)\n",
		       pi->num_slice_groups_minus1, pi->slice_group_map_type);
		if (pi->slice_group_map_type == 0) {
			for (i = 0; i <= pi->num_slice_groups_minus1; i++)
				br_ue(&r);	/* run_length_minus1[i] */
		} else if (pi->slice_group_map_type == 2) {
			for (i = 0; i < pi->num_slice_groups_minus1; i++) {
				br_ue(&r);	/* top_left[i] */
				br_ue(&r);	/* bottom_right[i] */
			}
		} else if (pi->slice_group_map_type == 3 ||
			   pi->slice_group_map_type == 4 ||
			   pi->slice_group_map_type == 5) {
			pi->slice_group_change_rate_minus1 = br_ue(&r);
		} else if (pi->slice_group_map_type == 6) {
			int n = br_ue(&r) + 1;	/* pic_size_in_map_units_minus1 */
			int bits = 1;

			while ((1 << bits) < (pi->num_slice_groups_minus1 + 1))
				bits++;
			for (i = 0; i < n; i++)
				br_u(&r, bits);	/* slice_group_id[i] */
		}
	}
	p->num_ref_idx_l0_default_active_minus1 = br_ue(&r);
	p->num_ref_idx_l1_default_active_minus1 = br_ue(&r);
	pi->weighted_pred = br_u(&r, 1);
	if (pi->weighted_pred)
		p->flags |= V4L2_H264_PPS_FLAG_WEIGHTED_PRED;
	pi->weighted_bipred_idc = br_u(&r, 2);
	p->weighted_bipred_idc = pi->weighted_bipred_idc;
	p->pic_init_qp_minus26 = br_se(&r);
	p->pic_init_qs_minus26 = br_se(&r);
	p->chroma_qp_index_offset = br_se(&r);
	pi->deblocking_filter_control_present = br_u(&r, 1);
	if (pi->deblocking_filter_control_present)
		p->flags |= V4L2_H264_PPS_FLAG_DEBLOCKING_FILTER_CONTROL_PRESENT;
	if (br_u(&r, 1))
		p->flags |= V4L2_H264_PPS_FLAG_CONSTRAINED_INTRA_PRED;
	pi->redundant_pic_cnt_present = br_u(&r, 1);
	if (pi->redundant_pic_cnt_present)
		p->flags |= V4L2_H264_PPS_FLAG_REDUNDANT_PIC_CNT_PRESENT;

	/*
	 * High-profile extension: without transform_8x8_mode_flag the driver
	 * never tells the hardware that 8x8 luma transforms are in use, and
	 * every high-profile stream decodes to noise (measured: x264 default
	 * high-profile output).  For 4:2:0 second_chroma_qp_index_offset is not
	 * used by the spec, but the field still has to be parsed so the bit
	 * reader stays aligned.
	 */
	if (high_profile(profile)) {
		int n;

		if (br_u(&r, 1))
			p->flags |= V4L2_H264_PPS_FLAG_TRANSFORM_8X8_MODE;
		if (br_u(&r, 1)) {	/* pic_scaling_matrix_present */
			n = 6 + (p->flags &
				 V4L2_H264_PPS_FLAG_TRANSFORM_8X8_MODE ? 2 : 0);
			for (i = 0; i < n; i++) {
				if (!br_u(&r, 1))
					continue;
				skip_scaling_list(&r, i < 6 ? 16 : 64);
			}
		}
		p->second_chroma_qp_index_offset = br_se(&r);
	}

	printf("PPS: id=%u sps=%u flags=0x%x qp=%d refs=%u/%u chroma=%d second=%d cabac=%d deblock_ctrl=%d weighted=%d/%d\n",
	       p->pic_parameter_set_id, p->seq_parameter_set_id, p->flags,
	       p->pic_init_qp_minus26, p->num_ref_idx_l0_default_active_minus1,
	       p->num_ref_idx_l1_default_active_minus1,
	       p->chroma_qp_index_offset, p->second_chroma_qp_index_offset,
	       pi->entropy_coding_mode, pi->deblocking_filter_control_present,
	       pi->weighted_pred, pi->weighted_bipred_idc);

	free(b);
	return 0;
}

static const char *slice_type_name(int t)
{
	static const char *n[] = { "P", "B", "I", "SP", "SI" };

	return (t >= 0 && t < 5) ? n[t] : "?";
}

static int ceil_log2(unsigned int v)
{
	int n = 0;
	unsigned int p = 1;

	while (p < v) {
		p <<= 1;
		n++;
	}
	return n;
}

/*
 * Parse one slice NAL (nal points at the NAL header byte).  Fills so and
 * computes header_bit_size in the V4L2 sense: offset in bits from the first
 * bit of the NAL header byte to the first bit of slice_data(), measured in
 * the byte stream (i.e. with emulation-prevention bytes counted).
 */
static int parse_slice(const unsigned char *nal, int len,
		       const struct sps_info *si, const struct pps_info *pi,
		       struct slice_info *so)
{
	struct v4l2_ctrl_h264_slice_params *c = &so->ctrl;
	int blen, st, i;
	int raw_bits;
	unsigned char *b;
	struct br r;

	memset(so, 0, sizeof(*so));
	if (len < 2 || !si || !pi)
		return -1;
	b = rbsp(nal + 1, len - 1, &blen);
	if (!b)
		return -1;
	r.p = b;
	r.bits = blen * 8;
	r.pos = 0;

	so->nal_ref_idc = nal[0] >> 5;
	so->nal_type = nal[0] & 0x1f;

	c->first_mb_in_slice = br_ue(&r);
	st = br_ue(&r);			/* slice_type syntax value 0..9 */
	so->slice_type_raw = st;
	so->slice_type_mod5 = st % 5;
	/* internal decisions use the modulo-5 form; the control itself gets the
	 * raw syntax value (lead's driver writes it to the hardware as-is). */
	c->slice_type = st % 5;
	so->pps_id = br_ue(&r);
	if (si->separate_colour_plane)
		c->colour_plane_id = br_u(&r, 2);
	so->frame_num = br_u(&r, si->log2_max_frame_num);
	if (!si->frame_mbs_only) {
		so->field_pic = br_u(&r, 1);
		if (so->field_pic)
			so->bottom_field = br_u(&r, 1);
	}
	if (so->nal_type == 5)
		so->idr_pic_id = br_ue(&r);
	if (si->ctrl.pic_order_cnt_type == 0) {
		so->poc_lsb = br_u(&r, si->log2_max_poc_lsb);
		if (pi->bottom_field_pic_order_in_frame_present &&
		    !so->field_pic)
			so->dpoc_bottom = br_se(&r);
	} else if (si->ctrl.pic_order_cnt_type == 1 &&
		   !si->delta_pic_order_always_zero) {
		so->dpoc0 = br_se(&r);
		if (pi->bottom_field_pic_order_in_frame_present &&
		    !so->field_pic)
			so->dpoc1 = br_se(&r);
	}
	if (pi->redundant_pic_cnt_present)
		so->redundant_pic_cnt = br_ue(&r);
	c->redundant_pic_cnt = so->redundant_pic_cnt;

	if (c->slice_type == 1)		/* B */
		so->direct_spatial = br_u(&r, 1);
	if (c->slice_type == 0 || c->slice_type == 1 || c->slice_type == 3) {
		so->override = br_u(&r, 1);
		if (so->override) {
			so->l0_active = br_ue(&r);
			if (c->slice_type == 1)
				so->l1_active = br_ue(&r);
		} else {
			so->l0_active =
				pi->ctrl.num_ref_idx_l0_default_active_minus1;
			so->l1_active =
				pi->ctrl.num_ref_idx_l1_default_active_minus1;
		}
	}
	c->num_ref_idx_l0_active_minus1 = so->l0_active;
	c->num_ref_idx_l1_active_minus1 = so->l1_active;

	/* ref_pic_list_modification() */
	if (c->slice_type != 2 && c->slice_type != 4) {	/* not I / SI */
		so->l0_mod = br_u(&r, 1);
		if (so->l0_mod) {
			for (;;) {
				int idc = br_ue(&r);

				so->l0_mod_ops++;
				if (idc == 0 || idc == 1)
					br_ue(&r);	/* abs_diff_pic_num_minus1 */
				else if (idc == 2)
					br_ue(&r);	/* long_term_pic_num */
				if (idc == 3)
					break;
			}
		}
	}
	if (c->slice_type == 1) {			/* B */
		so->l1_mod = br_u(&r, 1);
		if (so->l1_mod) {
			for (;;) {
				int idc = br_ue(&r);

				so->l1_mod_ops++;
				if (idc == 0 || idc == 1)
					br_ue(&r);
				else if (idc == 2)
					br_ue(&r);
				if (idc == 3)
					break;
			}
		}
	}

	/* pred_weight_table() */
	if ((pi->weighted_pred &&
	     (c->slice_type == 0 || c->slice_type == 3)) ||
	    (pi->weighted_bipred_idc == 1 && c->slice_type == 1)) {
		so->pred_weight = 1;
		so->luma_denom = br_ue(&r);
		if (si->chroma_array_type != 0)
			so->chroma_denom = br_ue(&r);
		for (i = 0; i <= so->l0_active; i++) {
			if (br_u(&r, 1)) {
				so->wp_l0_flags++;
				br_se(&r);
				br_se(&r);
			}
			if (si->chroma_array_type != 0 && br_u(&r, 1)) {
				so->wp_l0_flags++;
				br_se(&r);
				br_se(&r);
				br_se(&r);
				br_se(&r);
			}
		}
		if (c->slice_type == 1) {
			for (i = 0; i <= so->l1_active; i++) {
				if (br_u(&r, 1)) {
					so->wp_l1_flags++;
					br_se(&r);
					br_se(&r);
				}
				if (si->chroma_array_type != 0 && br_u(&r, 1)) {
					so->wp_l1_flags++;
					br_se(&r);
					br_se(&r);
					br_se(&r);
					br_se(&r);
				}
			}
		}
	}

	/* dec_ref_pic_marking() */
	if (so->nal_ref_idc != 0) {
		if (so->nal_type == 5) {
			so->no_output_prior = br_u(&r, 1);
			so->long_term_ref = br_u(&r, 1);
		} else {
			so->adaptive_marking = br_u(&r, 1);
			if (so->adaptive_marking) {
				for (;;) {
					int op = br_ue(&r);

					so->mmco_ops++;
					if (op == 0)
						break;
					if (op == 1 || op == 3)
						br_ue(&r);
					if (op == 2)
						br_ue(&r);
					if (op == 3 || op == 6)
						br_ue(&r);
					if (op == 4)
						br_ue(&r);
				}
			}
		}
	}

	if (pi->entropy_coding_mode &&
	    c->slice_type != 2 && c->slice_type != 4)
		so->cabac_init_idc = br_ue(&r);
	c->cabac_init_idc = so->cabac_init_idc;
	so->slice_qp_delta = br_se(&r);
	c->slice_qp_delta = so->slice_qp_delta;
	if (c->slice_type == 3 || c->slice_type == 4) {	/* SP / SI */
		if (c->slice_type == 3) {
			so->sp_for_switch = br_u(&r, 1);
			if (so->sp_for_switch)
				c->flags |= V4L2_H264_SLICE_FLAG_SP_FOR_SWITCH;
		}
		so->slice_qs_delta = br_se(&r);
		c->slice_qs_delta = so->slice_qs_delta;
	}
	if (pi->deblocking_filter_control_present) {
		so->deblock_idc = br_ue(&r);
		c->disable_deblocking_filter_idc = so->deblock_idc;
		if (so->deblock_idc != 1) {
			so->alpha = br_se(&r);
			so->beta = br_se(&r);
			c->slice_alpha_c0_offset_div2 = so->alpha;
			c->slice_beta_offset_div2 = so->beta;
		}
	}
	if (pi->num_slice_groups_minus1 > 0 &&
	    (pi->slice_group_map_type == 3 ||
	     pi->slice_group_map_type == 4 ||
	     pi->slice_group_map_type == 5)) {
		unsigned int rate = pi->slice_group_change_rate_minus1 + 1;
		int bits = ceil_log2(si->pic_size_in_map_units / rate + 1);

		so->slice_group_change_cycle = br_u(&r, bits);
	}
	/*
	 * H.264 7.3.3 end of slice_header(): with CABAC, cabac_alignment_one_bit
	 * pads the RBSP to a byte boundary before slice_data().  These bits are
	 * part of the offset the driver has to skip, and ffmpeg trace_headers
	 * reports them as cabac_alignment_one_bit elements.
	 */
	if (pi->entropy_coding_mode) {
		while (r.pos & 7)
			br_u(&r, 1);
	}

	if (so->direct_spatial)
		c->flags |= V4L2_H264_SLICE_FLAG_DIRECT_SPATIAL_MV_PRED;

	so->rbsp_header_bits = r.pos;
	raw_bits = rbsp_to_raw_bit(nal + 1, len - 1, r.pos,
				   &so->epb_before_header_end);
	so->header_bit_size = 8 + raw_bits;	/* + NAL header byte */
	c->header_bit_size = so->header_bit_size;

	/* UAPI: @slice_type "see H264 specification" -> raw syntax value
	 * (I is 2 or 7 for "all slices I"; the driver expects 7). */
	c->slice_type = st;

	free(b);
	return 0;
}

/* -------------------------------------------------------------- format --- */

static const char *fourcc_str(unsigned int f, char *b)
{
	b[0] = f & 0xff;
	b[1] = (f >> 8) & 0xff;
	b[2] = (f >> 16) & 0xff;
	b[3] = (f >> 24) & 0xff;
	b[4] = 0;
	return b;
}

static void show_fmt(const char *tag, struct v4l2_format *f)
{
	char b[5];

	printf("  %s: %ux%u %.4s planes=%u sizeimage=%u\n", tag,
	       f->fmt.pix_mp.width, f->fmt.pix_mp.height,
	       fourcc_str(f->fmt.pix_mp.pixelformat, b),
	       f->fmt.pix_mp.num_planes, f->fmt.pix_mp.plane_fmt[0].sizeimage);
}

static void print_slice(int au, int idx, const struct nal *n,
			const struct slice_info *sl)
{
	const struct v4l2_ctrl_h264_slice_params *c = &sl->ctrl;

	printf("SLICE au=%d nal=%d type=%d ref=%d first_mb=%u slice_type_raw=%d slice_type=%u(%s) pps=%u frame_num=%d field=%d bottom=%d idr_pic_id=%d poc_lsb=%d dpoc_bottom=%d dpoc0=%d dpoc1=%d redundant=%d direct=%d override=%d l0=%d l1=%d l0mod=%d l0ops=%d l1mod=%d l1ops=%d predw=%d luma_denom=%d chroma_denom=%d wp0=%d wp1=%d adaptive=%d mmco=%d no_out=%d long_term=%d cabac=%d qp=%d qs=%d sp_switch=%d deblock=%d alpha=%d beta=%d sgc=%d hbs=%u rbsp_bits=%u epb=%d\n",
	       au, idx, n->type, n->ref_idc, c->first_mb_in_slice,
	       sl->slice_type_raw, c->slice_type,
	       slice_type_name(sl->slice_type_mod5), sl->pps_id,
	       sl->frame_num, sl->field_pic, sl->bottom_field, sl->idr_pic_id,
	       sl->poc_lsb, sl->dpoc_bottom, sl->dpoc0, sl->dpoc1,
	       sl->redundant_pic_cnt, sl->direct_spatial, sl->override,
	       sl->l0_active, sl->l1_active, sl->l0_mod, sl->l0_mod_ops,
	       sl->l1_mod, sl->l1_mod_ops, sl->pred_weight, sl->luma_denom,
	       sl->chroma_denom, sl->wp_l0_flags, sl->wp_l1_flags,
	       sl->adaptive_marking, sl->mmco_ops, sl->no_output_prior,
	       sl->long_term_ref, sl->cabac_init_idc, sl->slice_qp_delta,
	       sl->slice_qs_delta, sl->sp_for_switch, sl->deblock_idc,
	       sl->alpha, sl->beta, sl->slice_group_change_cycle,
	       sl->header_bit_size, sl->rbsp_header_bits,
	       sl->epb_before_header_end);
}

static void fill_decode_params(struct v4l2_ctrl_h264_decode_params *dp,
			       const struct slice_info *sl)
{
	memset(dp, 0, sizeof(*dp));
	dp->nal_ref_idc = sl->nal_ref_idc;
	dp->frame_num = sl->frame_num;
	dp->idr_pic_id = sl->idr_pic_id;
	dp->pic_order_cnt_lsb = sl->poc_lsb & 0xffff;
	dp->delta_pic_order_cnt_bottom = sl->dpoc_bottom;
	dp->delta_pic_order_cnt0 = sl->dpoc0;
	dp->delta_pic_order_cnt1 = sl->dpoc1;
	if (sl->nal_type == 5)
		dp->flags |= V4L2_H264_DECODE_PARAM_FLAG_IDR_PIC;
	if (sl->field_pic)
		dp->flags |= V4L2_H264_DECODE_PARAM_FLAG_FIELD_PIC;
	if (sl->bottom_field)
		dp->flags |= V4L2_H264_DECODE_PARAM_FLAG_BOTTOM_FIELD;
	if (sl->slice_type_mod5 == V4L2_H264_SLICE_TYPE_P)
		dp->flags |= V4L2_H264_DECODE_PARAM_FLAG_PFRAME;
	if (sl->slice_type_mod5 == V4L2_H264_SLICE_TYPE_B)
		dp->flags |= V4L2_H264_DECODE_PARAM_FLAG_BFRAME;
}

/*
 * Build the per-frame DECODE_PARAMS/SLICE_PARAMS image:
 *   - POC (top/bottom) from SPS pic_order_cnt_type (lead's rule)
 *   - dpb[] describes every live reference picture, keyed by reference_ts
 *   - ref_pic_list0/1 (newest first) with index = dpb slot
 * g_refs is not modified here; commit_ref() does that after a successful
 * decode, so parse-only can simulate the same sequence.
 */
static void plan_frame(int ts, const struct slice_info *sl,
		       struct v4l2_ctrl_h264_decode_params *dp,
		       struct v4l2_ctrl_h264_slice_params *sp)
{
	int i, poc = frame_poc(sl, &g_si.ctrl);

	fill_decode_params(dp, sl);
	dp->top_field_order_cnt = poc;
	dp->bottom_field_order_cnt = poc;

	for (i = 0; i < g_nrefs; i++) {
		struct ref_frame *r = &g_refs[i];
		struct v4l2_h264_dpb_entry *e = &dp->dpb[r->slot];

		/*
		 * R140: reference_ts has to be in the units the driver compares
		 * against, i.e. the vb2 buffer timestamp in nanoseconds.  The probe
		 * puts the frame index into tv_sec, so the kernel-side value is
		 * index * 1e9.  Writing the bare index only ever matched frame 0,
		 * which is exactly the observed symptom: P1 (reference ts=0)
		 * decoded byte-exact, P2 (reference ts should be 1e9) logged
		 * "dpb: refs=0" and produced a wrong picture.
		 */
		e->reference_ts = (__u64)r->ts * 1000000000ULL;
		e->pic_num = (__u32)(r->frame_num & 0x7ffff);
		e->frame_num = (__u16)r->frame_num;
		e->fields = V4L2_H264_FRAME_REF;
		e->top_field_order_cnt = r->poc;
		e->bottom_field_order_cnt = r->poc;
		e->flags = V4L2_H264_DPB_ENTRY_FLAG_VALID |
			   V4L2_H264_DPB_ENTRY_FLAG_ACTIVE;
	}

	*sp = sl->ctrl;

	/* Reference lists only exist for P/SP/B.  Newest reference first. */
	if (sl->slice_type_mod5 == V4L2_H264_SLICE_TYPE_P ||
	    sl->slice_type_mod5 == V4L2_H264_SLICE_TYPE_SP ||
	    sl->slice_type_mod5 == V4L2_H264_SLICE_TYPE_B) {
		int want = sp->num_ref_idx_l0_active_minus1 + 1;

		if (want > g_nrefs)
			want = g_nrefs;
		if (want > V4L2_H264_REF_LIST_LEN)
			want = V4L2_H264_REF_LIST_LEN;
		if (want < 0)
			want = 0;
		for (i = 0; i < want; i++) {
			const struct ref_frame *r = &g_refs[g_nrefs - 1 - i];

			sp->ref_pic_list0[i].index = (__u8)r->slot;
			sp->ref_pic_list0[i].fields = V4L2_H264_FRAME_REF;
		}
		if (want)
			sp->num_ref_idx_l0_active_minus1 = want - 1;
		if (sl->slice_type_mod5 == V4L2_H264_SLICE_TYPE_B) {
			int want1 = sp->num_ref_idx_l1_active_minus1 + 1;

			if (want1 > g_nrefs)
				want1 = g_nrefs;
			if (want1 > V4L2_H264_REF_LIST_LEN)
				want1 = V4L2_H264_REF_LIST_LEN;
			if (want1 < 0)
				want1 = 0;
			for (i = 0; i < want1; i++) {
				const struct ref_frame *r =
					&g_refs[g_nrefs - 1 - i];

				sp->ref_pic_list1[i].index = (__u8)r->slot;
				sp->ref_pic_list1[i].fields =
					V4L2_H264_FRAME_REF;
			}
			if (want1)
				sp->num_ref_idx_l1_active_minus1 = want1 - 1;
		}
	}
	(void)ts;
}

static void print_frame_plan(int ts, int au, const struct slice_info *sl,
			     const struct v4l2_ctrl_h264_decode_params *dp,
			     const struct v4l2_ctrl_h264_slice_params *sp)
{
	int i, j;

	printf("FRAME ts=%d au=%d type=%s ref_idc=%d frame_num=%u poc=%d/%d dpb_n=%d l0=%u l1=%u",
	       ts, au,
	       sl->nal_type == 5 ? "IDR" :
	       (sl->slice_type_mod5 == V4L2_H264_SLICE_TYPE_P ? "P" :
		(sl->slice_type_mod5 == V4L2_H264_SLICE_TYPE_B ? "B" : "I")),
	       sl->nal_ref_idc, sl->frame_num, dp->top_field_order_cnt,
	       dp->bottom_field_order_cnt, g_nrefs,
	       (unsigned)sp->num_ref_idx_l0_active_minus1,
	       (unsigned)sp->num_ref_idx_l1_active_minus1);

	printf(" dpb=[");
	for (j = 0; j < V4L2_H264_NUM_DPB_ENTRIES; j++) {
		const struct v4l2_h264_dpb_entry *e = &dp->dpb[j];

		if (!(e->flags & V4L2_H264_DPB_ENTRY_FLAG_VALID))
			continue;
		printf("%d:ts=%llu,fn=%u,poc=%d ", j,
		       (unsigned long long)e->reference_ts,
		       (unsigned)e->frame_num, e->top_field_order_cnt);
	}
	printf("] list0=[");
	for (i = 0; i <= (int)sp->num_ref_idx_l0_active_minus1 &&
	     i < V4L2_H264_REF_LIST_LEN; i++)
		printf("%u,", sp->ref_pic_list0[i].index);
	printf("] list1=[");
	for (i = 0; i <= (int)sp->num_ref_idx_l1_active_minus1 &&
	     i < V4L2_H264_REF_LIST_LEN; i++)
		printf("%u,", sp->ref_pic_list1[i].index);
	printf("]\n");
}

/* A successfully decoded picture becomes a reference (IDR resets the DPB). */
static void commit_ref(int ts, const struct slice_info *sl, int poc)
{
	struct ref_frame *r;
	int slot = ts % V4L2_H264_NUM_DPB_ENTRIES;
	int i;

	if (sl->nal_type != 5 && sl->nal_ref_idc == 0)
		return;			/* non-reference picture */
	if (sl->nal_type == 5)
		refs_clear();		/* IDR resets the decoded picture buffer */

	for (i = 0; i < g_nrefs; i++) {
		if (g_refs[i].slot == slot) {
			memmove(&g_refs[i], &g_refs[i + 1],
				(g_nrefs - i - 1) * sizeof(*r));
			g_nrefs--;
			break;
		}
	}
	if (g_nrefs == V4L2_H264_NUM_DPB_ENTRIES) {
		memmove(&g_refs[0], &g_refs[1],
			(g_nrefs - 1) * sizeof(*r));
		g_nrefs--;
	}
	r = &g_refs[g_nrefs++];
	memset(r, 0, sizeof(*r));
	r->slot = slot;
	r->ts = (unsigned long long)ts;
	r->frame_num = sl->frame_num;
	r->poc = poc;
	r->nal_ref_idc = sl->nal_ref_idc;
}

/* Write one decoded frame; prefix != NULL -> "<prefix><i>.nv12". */
static void dump_frame(const struct buffer *b, const char *prefix, int idx)
{
	char path[512];
	int ofd;
	ssize_t wr;

	if (prefix)
		snprintf(path, sizeof(path), "%s%d.nv12", prefix, idx);
	else
		snprintf(path, sizeof(path), "/tmp/frame.nv12");
	ofd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0644);
	if (ofd < 0) {
		printf("frame dump %s: %s\n", path, strerror(errno));
		return;
	}
	wr = write(ofd, b->start, b->len);
	printf("frame dump: %zd/%zu bytes -> %s\n", wr, b->len, path);
	close(ofd);
}

/* --------------------------------------------------------------- ctrls --- */

static int set_ctrls(int fd, int req_fd, const struct v4l2_ctrl_h264_sps *sps,
		     const struct v4l2_ctrl_h264_pps *pps,
		     const struct v4l2_ctrl_h264_decode_params *dp,
		     const struct v4l2_ctrl_h264_slice_params *sl)
{
	struct v4l2_ext_control ctl[4];
	struct v4l2_ext_controls ec;
	unsigned int n = 0;

	memset(ctl, 0, sizeof(ctl));
	ctl[n].id = V4L2_CID_STATELESS_H264_SPS;
	ctl[n].ptr = (void *)sps;
	ctl[n].size = sizeof(*sps);
	n++;
	ctl[n].id = V4L2_CID_STATELESS_H264_PPS;
	ctl[n].ptr = (void *)pps;
	ctl[n].size = sizeof(*pps);
	n++;
	ctl[n].id = V4L2_CID_STATELESS_H264_DECODE_PARAMS;
	ctl[n].ptr = (void *)dp;
	ctl[n].size = sizeof(*dp);
	n++;
	if (sl) {
		ctl[n].id = V4L2_CID_STATELESS_H264_SLICE_PARAMS;
		ctl[n].ptr = (void *)sl;
		ctl[n].size = sizeof(*sl);
		n++;
	}

	memset(&ec, 0, sizeof(ec));
	/*
	 * With req_fd >= 0 the parameters are stored in that media request
	 * instead of the handler's current value; the driver applies them right
	 * before it programs the picture, which is what makes them per-picture.
	 */
	if (req_fd >= 0) {
		ec.which = V4L2_CTRL_WHICH_REQUEST_VAL;
		ec.request_fd = req_fd;
	} else {
		ec.which = V4L2_CTRL_WHICH_CUR_VAL;
	}
	ec.count = n;
	ec.controls = ctl;

	return ioctl(fd, VIDIOC_S_EXT_CTRLS, &ec);
}

/*
 * Optional controls: DECODE_MODE=SLICE_BASED(0) and START_CODE=ANNEX_B(1).
 * A driver that does not have them (older build) must not make the whole
 * probe fail, so this is a separate best-effort call.
 */
static void set_optional_ctrls(int fd)
{
	struct v4l2_ext_control ctl[2];
	struct v4l2_ext_controls ec;

	memset(ctl, 0, sizeof(ctl));
	ctl[0].id = V4L2_CID_STATELESS_H264_DECODE_MODE;
	ctl[0].value = V4L2_STATELESS_H264_DECODE_MODE_SLICE_BASED;
	ctl[1].id = V4L2_CID_STATELESS_H264_START_CODE;
	ctl[1].value = V4L2_STATELESS_H264_START_CODE_ANNEX_B;

	memset(&ec, 0, sizeof(ec));
	ec.which = V4L2_CTRL_WHICH_CUR_VAL;
	ec.count = 2;
	ec.controls = ctl;
	if (ioctl(fd, VIDIOC_S_EXT_CTRLS, &ec) < 0)
		printf("optional DECODE_MODE/START_CODE: %s (ignored)\n",
		       strerror(errno));
}

/*
 * ---------------------------------------------------------------- requests --
 *
 * Stateless decoding the mainline way: the bitstream buffer and the controls
 * that describe it travel together in a media request, queued atomically.  The
 * request has a file descriptor of its own and is created through the media
 * device that wraps the video node (/dev/mediaN), so the probe has to find that
 * node before it can allocate one.
 */
static int g_request_mode;
static int g_media_fd = -1;
static int g_req_fd = -1;

static int media_open(void)
{
	int i;

	for (i = 0; i < 10; i++) {
		char path[32];
		int fd;

		snprintf(path, sizeof(path), "/dev/media%d", i);
		fd = open(path, O_RDWR | O_NONBLOCK);
		if (fd >= 0) {
			printf("media device: %s\n", path);
			return fd;
		}
	}

	printf("no /dev/mediaN found: driver has no request-capable media device\n");
	return -1;
}

static int request_alloc(void)
{
	int fd = -1;

	if (g_media_fd < 0)
		return -1;
	if (ioctl(g_media_fd, MEDIA_IOC_REQUEST_ALLOC, &fd) < 0) {
		printf("MEDIA_IOC_REQUEST_ALLOC: %s\n", strerror(errno));
		return -1;
	}
	printf("request fd: %d\n", fd);
	return fd;
}

static int request_ctl(int req_fd, unsigned long cmd, const char *tag)
{
	if (ioctl(req_fd, cmd, 0) < 0) {
		printf("  %s: %s\n", tag, strerror(errno));
		return -1;
	}
	return 0;
}

/* -------------------------------------------------------------- buffers --- */

static int map_buffer(int fd, enum v4l2_buf_type type, struct buffer *b,
		      unsigned int index)
{
	struct v4l2_buffer buf;
	struct v4l2_plane planes[1];

	memset(&buf, 0, sizeof(buf));
	memset(planes, 0, sizeof(planes));
	buf.type = type;
	buf.memory = V4L2_MEMORY_MMAP;
	buf.index = index;
	buf.m.planes = planes;
	buf.length = 1;
	if (ioctl(fd, VIDIOC_QUERYBUF, &buf) < 0) {
		printf("QUERYBUF %d: %s\n", type, strerror(errno));
		return -1;
	}
	b->len = planes[0].length;
	b->start = mmap(NULL, b->len, PROT_READ | PROT_WRITE, MAP_SHARED, fd,
			planes[0].m.mem_offset);
	if (b->start == MAP_FAILED) {
		printf("MMAP %d: %s\n", type, strerror(errno));
		return -1;
	}
	return 0;
}

static int qbuf(int fd, enum v4l2_buf_type type, struct buffer *b,
		const unsigned char *data, size_t n, unsigned long long ts,
		int req_fd)
{
	struct v4l2_buffer buf;
	struct v4l2_plane planes[1];

	if (data && n > b->len) {
		printf("QBUF %d: %zu > %zu\n", type, n, b->len);
		return -1;
	}
	if (data && n)
		memcpy(b->start, data, n);

	memset(&buf, 0, sizeof(buf));
	memset(planes, 0, sizeof(planes));
	buf.type = type;
	buf.memory = V4L2_MEMORY_MMAP;
	buf.index = 0;
	buf.m.planes = planes;
	buf.length = 1;
	planes[0].length = b->len;
	if (data)
		planes[0].bytesused = n;
	/*
	 * TIMESTAMP_COPY queues copy this into vb->timestamp on QBUF for OUTPUT
	 * buffers (videobuf2-v4l2.c __copy_timestamp()); the driver then stores
	 * it as the DPB slot key and m2m copies it to the CAPTURE buffer.
	 */
	buf.timestamp.tv_sec = (time_t)ts;
	buf.timestamp.tv_usec = 0;
	/*
	 * In request mode the buffer is bound to the request instead of being
	 * queued: it only reaches the driver when MEDIA_REQUEST_IOC_QUEUE runs.
	 */
	if (req_fd >= 0) {
		buf.flags |= V4L2_BUF_FLAG_REQUEST_FD;
		buf.request_fd = req_fd;
	}
	if (ioctl(fd, VIDIOC_QBUF, &buf) < 0) {
		printf("QBUF %d: %s\n", type, strerror(errno));
		return -1;
	}
	return 0;
}

static int dqbuf(int fd, enum v4l2_buf_type type, const char *tag,
		 struct v4l2_buffer *out)
{
	struct v4l2_buffer b;
	struct v4l2_plane planes[1];

	memset(&b, 0, sizeof(b));
	memset(planes, 0, sizeof(planes));
	b.type = type;
	b.memory = V4L2_MEMORY_MMAP;
	b.m.planes = planes;
	b.length = 1;
	if (ioctl(fd, VIDIOC_DQBUF, &b) < 0) {
		printf("  DQBUF %s: %s\n", tag, strerror(errno));
		return -1;
	}
	printf("  DQBUF %s: index=%u bytesused=%u flags=0x%x ts=%lld.%06ld%s\n",
	       tag, b.index, planes[0].bytesused, b.flags,
	       (long long)b.timestamp.tv_sec, (long)b.timestamp.tv_usec,
	       (b.flags & V4L2_BUF_FLAG_ERROR) ? " ERROR" : "");
	if (out)
		*out = b;
	return (b.flags & V4L2_BUF_FLAG_ERROR) ? -2 : 0;
}

/* ------------------------------------------------------------- helpers --- */

static void selftest(void)
{
	static const unsigned char a[] = { 0x88, 0x84, 0x00, 0x0f };
	/* payload 00 00 03 01 80 -> RBSP 00 00 01 80 (one EPB) */
	static const unsigned char b[] = { 0x00, 0x00, 0x03, 0x01, 0x80 };
	/* payload 00 00 03 00 00 03 01 80 -> RBSP 00 00 00 00 01 80 */
	static const unsigned char c[] = { 0x00, 0x00, 0x03, 0x00, 0x00, 0x03,
					   0x01, 0x80 };
	int epb;
	int r;

	/* no EPB: 8 rbsp bits == 8 raw bits */
	r = rbsp_to_raw_bit(a, sizeof(a), 8, &epb);
	printf("selftest plain: raw=%d epb=%d (want 8/0)\n", r, epb);
	/* two rbsp bytes consumed, EPB at the boundary -> 24 raw bits */
	r = rbsp_to_raw_bit(b, sizeof(b), 16, &epb);
	printf("selftest epb:   raw=%d epb=%d (want 24/1)\n", r, epb);
	/* 2 full bytes + 4 bits of the next rbsp byte, after the EPB -> 28/1 */
	r = rbsp_to_raw_bit(b, sizeof(b), 20, &epb);
	printf("selftest mid:   raw=%d epb=%d (want 28/1)\n", r, epb);
	/* four rbsp bytes consumed, two EPBs -> 48 raw bits */
	r = rbsp_to_raw_bit(c, sizeof(c), 32, &epb);
	printf("selftest epb2:  raw=%d epb=%d (want 48/2)\n", r, epb);
}

int main(int argc, char **argv)
{
	const char *dev = "/dev/video0";
	const char *file = NULL;
	struct v4l2_capability cap = {0};
	struct v4l2_format f = {0};
	struct v4l2_requestbuffers rb = {0};
	struct v4l2_ctrl_h264_sps sps;
	struct v4l2_ctrl_h264_pps pps;
	struct v4l2_ctrl_h264_decode_params dp;
	struct v4l2_ctrl_h264_slice_params sp;
	struct v4l2_buffer cap_dq;
	struct buffer outb = {0}, capb = {0};
	struct pollfd pfd;
	unsigned char *stream = NULL;
	size_t slen = 0;
	enum v4l2_buf_type t;
	int parse_only = 0, all_aus = 0, nals = 0, naus = 0;
	int frames = 1, nframes = 1;
	const char *dump_prefix = NULL;
	int fd, ret, i, ai;
	int streaming = 0;
	int fail = 0;
	size_t max_au = 0;

	setvbuf(stdout, NULL, _IONBF, 0);

	ai = 1;
	while (ai < argc) {
		const char *a = argv[ai];

		if (!strcmp(a, "-p") || !strcmp(a, "--parse-only")) {
			parse_only = 1;
			ai++;
		} else if (!strcmp(a, "-a") || !strcmp(a, "--all-aus")) {
			all_aus = 1;
			ai++;
		} else if (!strcmp(a, "--selftest")) {
			selftest();
			return 0;
		} else if (!strcmp(a, "--frames")) {
			if (ai + 1 >= argc)
				goto usage;
			frames = atoi(argv[ai + 1]);
			ai += 2;
		} else if (!strncmp(a, "--frames=", 9)) {
			frames = atoi(a + 9);
			ai++;
		} else if (!strcmp(a, "--dump-prefix")) {
			if (ai + 1 >= argc)
				goto usage;
			dump_prefix = argv[ai + 1];
			ai += 2;
		} else if (!strncmp(a, "--dump-prefix=", 14)) {
			dump_prefix = a + 14;
			ai++;
		} else if (!strcmp(a, "--request")) {
			g_request_mode = 1;
			ai++;
		} else if (a[0] == '-') {
			goto usage;
		} else {
			break;
		}
	}
	{
		int npos = argc - ai;

		if (npos >= 2) {
			dev = argv[ai];
			file = argv[ai + 1];
		} else if (npos == 1) {
			if (parse_only)
				file = argv[ai];
			else
				dev = argv[ai];
		}
	}
	if (frames < 1)
		frames = 1;
	if (!file)
		frames = 1;
	goto args_done;

usage:
	printf("usage: %s [options] [dev] [stream.h264]\n"
	       "  -p, --parse-only      parse & print slice/DPB plan, no device\n"
	       "  -a, --all-aus         submit every AU (same as --frames <n_au>)\n"
	       "      --frames N        decode the first N AUs (default 1)\n"
	       "      --dump-prefix P   write P<i>.nv12 per frame (default /tmp/frame.nv12)\n"
	       "      --request      queue each picture through a media request\n"
	       "      --selftest        EPB/raw mapping selftest\n",
	       argv[0]);
	return 2;

args_done:

	memset(&sps, 0, sizeof(sps));
	memset(&pps, 0, sizeof(pps));
	memset(&dp, 0, sizeof(dp));

	if (file) {
		FILE *fp = fopen(file, "rb");
		int have_sps = 0, have_pps = 0;
		int cur_start = 0, has_vcl = 0, cur_vcls = 0;
		int first_vcl = -1;

		if (!fp) {
			printf("open %s: %s\n", file, strerror(errno));
			return 1;
		}
		fseek(fp, 0, SEEK_END);
		slen = ftell(fp);
		fseek(fp, 0, SEEK_SET);
		stream = malloc(slen);
		if (!stream || fread(stream, 1, slen, fp) != slen) {
			printf("read %s failed\n", file);
			return 1;
		}
		fclose(fp);
		printf("stream %s: %zu bytes\n", file, slen);

		nals = find_nals(stream, slen);
		if (!nals) {
			printf("no NAL units found\n");
			return 1;
		}
		memset(&g_si, 0, sizeof(g_si));
		memset(&g_pi, 0, sizeof(g_pi));

		for (i = 0; i < nals; i++) {
			int type = g_nals[i].type;

			if (type == 7) {
				if (parse_sps(stream + g_nals[i].off,
					      g_nals[i].len, &g_si) == 0)
					have_sps = 1;
				else
					printf("SPS parse failed\n");
			} else if (type == 8) {
				if (parse_pps(stream + g_nals[i].off,
					      g_nals[i].len, &g_pi,
					      g_si.ctrl.profile_idc) == 0)
					have_pps = 1;
				else
					printf("PPS parse failed\n");
			} else if (type == 1 || type == 5) {
				if (!have_sps || !have_pps) {
					printf("slice before SPS/PPS, skipped\n");
					continue;
				}
				if (parse_slice(stream + g_nals[i].off,
						g_nals[i].len, &g_si, &g_pi,
						&g_slices[i]) < 0) {
					printf("slice parse failed\n");
					continue;
				}
				g_vcl[i] = 1;
				if (g_slices[i].ctrl.first_mb_in_slice == 0 &&
				    has_vcl) {
					g_aus[naus].first_nal = cur_start;
					g_aus[naus].last_nal = i - 1;
					g_aus[naus].slice_nal = first_vcl;
					g_aus[naus].nslices = cur_vcls;
					naus++;
					cur_start = i;
					has_vcl = 0;
					cur_vcls = 0;
					first_vcl = -1;
				}
				has_vcl = 1;
				if (first_vcl < 0)
					first_vcl = i;
				cur_vcls++;
				print_slice(naus, i, &g_nals[i], &g_slices[i]);
			} else {
				/* non-VCL after a picture starts the next AU */
				if (has_vcl) {
					g_aus[naus].first_nal = cur_start;
					g_aus[naus].last_nal = i - 1;
					g_aus[naus].slice_nal = first_vcl;
					g_aus[naus].nslices = cur_vcls;
					naus++;
					cur_start = i;
					has_vcl = 0;
					cur_vcls = 0;
					first_vcl = -1;
				}
			}
		}
		if (has_vcl) {
			g_aus[naus].first_nal = cur_start;
			g_aus[naus].last_nal = nals - 1;
			g_aus[naus].slice_nal = first_vcl;
			g_aus[naus].nslices = cur_vcls;
			naus++;
		}
		memcpy(&sps, &g_si.ctrl, sizeof(sps));
		memcpy(&pps, &g_pi.ctrl, sizeof(pps));
		printf("AUs: %d\n", naus);
		for (ai = 0; ai < naus; ai++) {
			size_t s = g_nals[g_aus[ai].first_nal].start;
			size_t e = g_nals[g_aus[ai].last_nal].off +
				   g_nals[g_aus[ai].last_nal].len;
			const struct slice_info *sl =
				&g_slices[g_aus[ai].slice_nal];

			printf("AU %d: NALs %d..%d slice NAL %d type=%d hbs=%u size=%zu\n",
			       ai, g_aus[ai].first_nal, g_aus[ai].last_nal,
			       g_aus[ai].slice_nal,
			       g_nals[g_aus[ai].slice_nal].type,
			       sl->header_bit_size, e - s);
			if (g_aus[ai].nslices > 1)
				printf("AU %d: WARNING %d slices, driver handles 1 (using first)\n",
				       ai, g_aus[ai].nslices);
			if (e - s > max_au)
				max_au = e - s;
		}
		if (!naus) {
			printf("no access unit found\n");
			if (parse_only)
				return 1;
		}
	}

	/* Clamp --frames to the parsed AU count; -a/--all-aus means all. */
	if (file) {
		if (all_aus)
			frames = naus;
		if (frames > naus) {
			printf("frames=%d > AUs=%d, clamping\n", frames, naus);
			frames = naus;
		}
		if (frames < 1)
			frames = 1;
		nframes = frames;
	} else {
		nframes = 1;
	}

	if (parse_only) {
		/*
		 * Report the same per-frame DPB/reference plan the device run
		 * would use, without touching /dev/video0.
		 */
		if (file) {
			refs_clear();
			for (i = 0; i < nframes; i++) {
				const struct slice_info *sl;

				if (!g_vcl[g_aus[i].slice_nal]) {
					printf("AU %d has no parsable slice\n", i);
					break;
				}
				sl = &g_slices[g_aus[i].slice_nal];
				plan_frame(i, sl, &dp, &sp);
				print_frame_plan(i, i, sl, &dp, &sp);
				commit_ref(i, sl, frame_poc(sl, &g_si.ctrl));
			}
		}
		return 0;
	}

	fd = open(dev, O_RDWR);
	if (fd < 0) {
		printf("open %s: %s\n", dev, strerror(errno));
		return 1;
	}

	if (ioctl(fd, VIDIOC_QUERYCAP, &cap) < 0) {
		printf("QUERYCAP: %s\n", strerror(errno));
		return 1;
	}
	printf("driver=%s card=%s\n", cap.driver, cap.card);

	memset(&f, 0, sizeof(f));
	f.type = V4L2_BUF_TYPE_VIDEO_CAPTURE_MPLANE;
	if (!file) {
		f.fmt.pix_mp.width = 1920;
		f.fmt.pix_mp.height = 1088;
	} else {
		/*
		 * R148: ask for the *display* size (SPS cropping applied), not the
		 * macroblock-aligned coded size.  The driver honours it and
		 * publishes a tightly packed NV12 frame, so the buffer of a
		 * 1920x1080 stream is exactly 1920x1080 and no client-side cropping
		 * is needed to compare it with ffmpeg.
		 */
		if (g_si.disp_w && g_si.disp_h) {
			f.fmt.pix_mp.width = g_si.disp_w;
			f.fmt.pix_mp.height = g_si.disp_h;
		} else {
			f.fmt.pix_mp.width =
				(sps.pic_width_in_mbs_minus1 + 1) * 16;
			f.fmt.pix_mp.height =
				(sps.pic_height_in_map_units_minus1 + 1) * 16;
		}
	}
	f.fmt.pix_mp.pixelformat = V4L2_PIX_FMT_NV12;
	f.fmt.pix_mp.num_planes = 1;
	if (ioctl(fd, VIDIOC_S_FMT, &f) < 0)
		printf("S_FMT cap: %s\n", strerror(errno));
	else
		show_fmt("S_FMT cap", &f);

	/* The OUTPUT (bitstream) format keeps the coded size: that is the buffer
	 * the access unit is copied into. */
	memset(&f, 0, sizeof(f));
	f.type = V4L2_BUF_TYPE_VIDEO_OUTPUT_MPLANE;
	f.fmt.pix_mp.width = (sps.pic_width_in_mbs_minus1 + 1) * 16;
	f.fmt.pix_mp.height = (sps.pic_height_in_map_units_minus1 + 1) * 16;
	if (!file) {
		f.fmt.pix_mp.width = 1920;
		f.fmt.pix_mp.height = 1088;
	}
	f.fmt.pix_mp.pixelformat = V4L2_PIX_FMT_H264_SLICE;
	f.fmt.pix_mp.num_planes = 1;
	f.fmt.pix_mp.plane_fmt[0].sizeimage = max_au ? max_au : (slen ? slen : 4096);
	if (ioctl(fd, VIDIOC_S_FMT, &f) < 0)
		printf("S_FMT out: %s\n", strerror(errno));
	else
		show_fmt("S_FMT out", &f);

	if (!file) {
		memset(&sps, 0, sizeof(sps));
		sps.profile_idc = 100;
		sps.level_idc = 41;
		sps.chroma_format_idc = 1;
		sps.log2_max_pic_order_cnt_lsb_minus4 = 2;
		sps.max_num_ref_frames = 1;
		sps.pic_width_in_mbs_minus1 = 119;
		sps.pic_height_in_map_units_minus1 = 67;
		sps.flags = V4L2_H264_SPS_FLAG_FRAME_MBS_ONLY |
			    V4L2_H264_SPS_FLAG_DIRECT_8X8_INFERENCE;
		pps.flags = V4L2_H264_PPS_FLAG_DEBLOCKING_FILTER_CONTROL_PRESENT;
		dp.nal_ref_idc = 3;
		dp.flags = V4L2_H264_DECODE_PARAM_FLAG_IDR_PIC;
	}

	set_optional_ctrls(fd);

	memset(&rb, 0, sizeof(rb));
	rb.count = NBUF;
	rb.type = V4L2_BUF_TYPE_VIDEO_OUTPUT_MPLANE;
	rb.memory = V4L2_MEMORY_MMAP;
	ret = ioctl(fd, VIDIOC_REQBUFS, &rb);
	/*
	 * V4L2_BUF_CAP_SUPPORTS_REQUESTS is what a stateless client (GStreamer's
	 * v4l2slh264dec, v4l2-compliance's request tests) greps for, so print it.
	 */
	printf("REQBUFS out: %s caps=0x%x%s\n",
	       ret < 0 ? strerror(errno) : "ok", rb.capabilities,
	       (rb.capabilities & V4L2_BUF_CAP_SUPPORTS_REQUESTS) ?
	       " [SUPPORTS_REQUESTS]" : "");
	memset(&rb, 0, sizeof(rb));
	rb.count = NBUF;
	rb.type = V4L2_BUF_TYPE_VIDEO_CAPTURE_MPLANE;
	rb.memory = V4L2_MEMORY_MMAP;
	ret = ioctl(fd, VIDIOC_REQBUFS, &rb);
	printf("REQBUFS cap: %s caps=0x%x\n",
	       ret < 0 ? strerror(errno) : "ok", rb.capabilities);

	if (map_buffer(fd, V4L2_BUF_TYPE_VIDEO_OUTPUT_MPLANE, &outb, 0) < 0)
		return 1;
	if (map_buffer(fd, V4L2_BUF_TYPE_VIDEO_CAPTURE_MPLANE, &capb, 0) < 0)
		return 1;
	memset(capb.start, 0x5a, 256);	/* poison, so decoded luma is obvious */

	refs_clear();
	pfd.fd = fd;
	pfd.events = POLLIN | POLLERR;

	for (i = 0; i < nframes; i++) {
		const unsigned char *data = NULL;
		size_t len = 0;
		int au = i;
		const struct slice_info *sl = NULL;
		int poc = 0;

		memset(&cap_dq, 0, sizeof(cap_dq));

		/*
		 * Request mode: one request per picture.  It has to exist before
		 * the controls are set, because in this mode they are stored in
		 * the request rather than in the handler.
		 */
		if (g_request_mode) {
			if (g_media_fd < 0) {
				g_media_fd = media_open();
				if (g_media_fd < 0) {
					fail = 1;
					break;
				}
			}
			if (g_req_fd < 0) {
				g_req_fd = request_alloc();
				if (g_req_fd < 0) {
					fail = 1;
					break;
				}
			}
		}

		if (file) {
			if (au >= naus || !g_vcl[g_aus[au].slice_nal]) {
				printf("AU %d has no parsable slice, stop\n", au);
				fail = 1;
				break;
			}
			sl = &g_slices[g_aus[au].slice_nal];
			{
				size_t s = g_nals[g_aus[au].first_nal].start;
				size_t e = g_nals[g_aus[au].last_nal].off +
					   g_nals[g_aus[au].last_nal].len;

				data = stream + s;
				len = e - s;
			}
			poc = frame_poc(sl, &g_si.ctrl);
			plan_frame(i, sl, &dp, &sp);
			print_frame_plan(i, au, sl, &dp, &sp);
			ret = set_ctrls(fd, g_request_mode ? g_req_fd : -1, &sps,
					&pps, &dp, &sp);
			printf("AU %d S_EXT_CTRLS(SPS/PPS/DP/SP): %s (hbs=%u first_mb=%u qp=%d deblock=%u type=%u ts=%d)\n",
			       au, ret < 0 ? strerror(errno) : "ok",
			       sl->header_bit_size, sp.first_mb_in_slice,
			       sp.slice_qp_delta,
			       sp.disable_deblocking_filter_idc,
			       sp.slice_type, i);
			if (ret < 0) {
				fail = 1;
				break;
			}
		} else {
			ret = set_ctrls(fd, g_request_mode ? g_req_fd : -1, &sps,
					&pps, &dp, NULL);
			printf("S_EXT_CTRLS(SPS/PPS/DP): %s\n",
			       ret < 0 ? strerror(errno) : "ok");
			if (ret < 0) {
				fail = 1;
				break;
			}
		}

		if (qbuf(fd, V4L2_BUF_TYPE_VIDEO_CAPTURE_MPLANE, &capb, NULL, 0,
			 i, -1) < 0) {
			fail = 1;
			break;
		}
		if (qbuf(fd, V4L2_BUF_TYPE_VIDEO_OUTPUT_MPLANE, &outb, data, len,
			 i, g_request_mode ? g_req_fd : -1) < 0) {
			fail = 1;
			break;
		}
		if (!streaming) {
			t = V4L2_BUF_TYPE_VIDEO_OUTPUT_MPLANE;
			printf("STREAMON out: %s\n",
			       ioctl(fd, VIDIOC_STREAMON, &t) < 0 ?
			       strerror(errno) : "ok");
			t = V4L2_BUF_TYPE_VIDEO_CAPTURE_MPLANE;
			printf("STREAMON cap: %s\n",
			       ioctl(fd, VIDIOC_STREAMON, &t) < 0 ?
			       strerror(errno) : "ok");
			streaming = 1;
		}
		/*
		 * The request is queued last: that is the point where the output
		 * buffer and its controls become visible to the driver together,
		 * and where mtk_vdec_device_run() is finally scheduled.
		 */
		if (g_request_mode &&
		    request_ctl(g_req_fd, MEDIA_REQUEST_IOC_QUEUE,
				"MEDIA_REQUEST_IOC_QUEUE")) {
			fail = 1;
			break;
		}

		ret = poll(&pfd, 1, 3000);
		if (ret <= 0) {
			printf("  poll frame %d: %s\n", i,
			       ret == 0 ? "timeout" : strerror(errno));
			fail = 1;
			break;
		}
		dqbuf(fd, V4L2_BUF_TYPE_VIDEO_OUTPUT_MPLANE, "out", NULL);
		ret = dqbuf(fd, V4L2_BUF_TYPE_VIDEO_CAPTURE_MPLANE, "cap",
			    &cap_dq);
		if (ret == 0) {
			if (dump_prefix)
				dump_frame(&capb, dump_prefix, i);
			/* only a successfully decoded reference enters the DPB */
			if (file && sl)
				commit_ref(i, sl, poc);
			/*
			 * A completed request reports itself readable on its own
			 * fd; that is the signal a real client waits on instead
			 * of the capture queue.  Then reinit it so the next
			 * picture can reuse the same request.
			 */
			if (g_request_mode) {
				struct pollfd rfd = { .fd = g_req_fd,
						      .events = POLLIN };
				int rp = poll(&rfd, 1, 1000);

				printf("  request poll: %d%s\n", rp,
				       (rp > 0 && (rfd.revents & POLLIN)) ?
				       " readable" : "");
				if (request_ctl(g_req_fd,
						MEDIA_REQUEST_IOC_REINIT,
						"MEDIA_REQUEST_IOC_REINIT")) {
					fail = 1;
					break;
				}
			}
		} else {
			printf("frame %d: CAPTURE DQBUF error, stop\n", i);
			fail = 1;
			break;
		}
		if (!file)
			break;
	}

	/*
	 * Default behaviour (no --dump-prefix) is unchanged: the last decoded
	 * frame goes to /tmp/frame.nv12 before STREAMOFF.
	 */
	if (!dump_prefix)
		dump_frame(&capb, NULL, 0);
	else
		printf("frame dumps written with prefix '%s' (%d frame(s) submitted)\n",
		       dump_prefix, i);
	fflush(stdout);
	_exit(fail ? 1 : 0);

	(void)nals;
	return 0;
}
