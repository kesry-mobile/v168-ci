static double now_s(void);    /* defined further down */

static unsigned g_real_fix;   /* NMEA GGA with a non-zero quality field */
static double g_t0;           /* run start, for REAL_FIX timestamps */

/* MTK_GPS_MSG_FIX_READY only means the DSP came up: it arrives indoors with
 * zero satellites and 25 default-position NMEA lines.  A real fix is a GGA
 * whose quality field is non-zero, so watch the NMEA for one.  The fields
 * after "GGA," are: time, lat, N, lon, E, quality, satellites, ...
 */
static void scan_for_fix(const char *s)
{
    const char *p = s;

    if (g_real_fix)
        return;
    while ((p = strstr(p, "GGA,")) != NULL) {
        const char *q = p + 4;
        int fields = 0;

        while (*q && *q != '*' && fields < 5) {
            if (*q == ',')
                fields++;
            q++;
        }
        if (fields == 5 && *q >= '1' && *q <= '9') {
            g_real_fix = 1;
            printf("REAL_FIX quality=%c at t=%.0fs\n", *q, now_s() - g_t0);
            fflush(stdout);
            return;
        }
        p = q;
    }
}
