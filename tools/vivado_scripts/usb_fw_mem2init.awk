# usb_host_fw.mem (one 32-bit hex word per line) -> RAMB36 INIT_xx strings for ram_reg_<r>_<h>
# cell k = 2r+h holds bits [4k+3:4k]; word a -> INIT_(a/64), nibble a%64 (LSB first)
{ w = tolower($1); gsub(/[^0-9a-f]/, "", w); if (w == "") next; while (length(w) < 8) w = "0" w; word[n++] = w }
END {
  for (r = 0; r < 4; r++) for (h = 0; h < 2; h++) {
    k = 2*r + h
    for (i = 0; i < 128; i++) {
      s = ""
      for (j = 63; j >= 0; j--) {
        a = i*64 + j
        nib = (a < n) ? substr(word[a], 8 - k, 1) : "0"
        s = s toupper(nib)
      }
      printf "%d_%d INIT_%02X 256'h%s\n", r, h, i, s
    }
  }
}
