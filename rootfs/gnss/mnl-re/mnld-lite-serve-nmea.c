/* Tail of cb_nmea_output_to_app() in serve mode: publish, do not print.
 *
 * In the test modes the NMEA is echoed to stdout (that is what the F5 captures
 * parse); under the daemon stdout is the journal, so the bytes go to the
 * socket/pty readers instead and nothing is echoed. */
	serve_publish(buffer, length);

	if (!serve_on) {
		if (length < sizeof(line)) {
			memcpy(line, buffer, length);
			line[length] = '\0';
			printf("NMEA %s", line);
		} else {
			printf("NMEA <large chunk %u bytes>\n", length);
		}
		fflush(stdout);
	}
	return MTK_GPS_SUCCESS;
}
