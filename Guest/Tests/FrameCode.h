/* MotionProbe.cs draws two color guards around sixteen cells, least significant bit first.
 * Call with a row of four-byte pixels. red is 0 for RGBA and 2 for BGRA. */
static int wb_frame_id(const uint8_t *row, size_t width, int red)
{
    const int blue = 2 - red;
    for (size_t x = 0; x + 310 < width; x++) {
        const uint8_t *p = row + 4 * x;
        if (p[red] < 190 || p[1] > 85 || p[blue] < 85 || p[blue] > 210) {
            continue;
        }
        const uint8_t *end = p + 310 * 4;
        if (end[red] < 190 || end[1] < 150 || end[blue] > 85) {
            continue;
        }
        int code = 0;
        int i;
        for (i = 0; i < 16; i++) {
            const uint8_t *cell = p + 4 * (22 + i * 18);
            if (cell[red] > 185 && cell[1] > 185 && cell[blue] > 185) {
                code |= 1 << i;
            } else if (cell[red] > 75 || cell[1] < 75 || cell[1] > 190 ||
                       cell[blue] < 75 || cell[blue] > 190) {
                break;
            }
        }
        if (i == 16) {
            return code;
        }
    }
    return -1;
}
