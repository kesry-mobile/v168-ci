if (g_real_fix && getenv("MNL_EXIT_ON_FIX"))
    break;
/* Default: run the whole runtime.  FIX_READY arrives with no satellites at
 * all, so exiting on it used to end an outdoor cold-start wait about a
 * second in; MNL_STOP_ON_FIX=1 restores that old behaviour. */
if (getenv("MNL_STOP_ON_FIX") && g_fix_ready && g_nmea_lines)
    break;
