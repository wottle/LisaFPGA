# Decode a raw USB ILA capture (CSV from usb_raw_session.tcl) into packets. Written with an AI assistant.
#   awk -v port=0 -f tools/vivado_scripts/decode_usb_csv.awk ila_<tag>.csv
# Samples are 60 MHz (59.975): a full-speed bit is 5 samples, a low-speed bit 40.
# Line states are printed in full-speed polarity (J = D+ high); a port whose root device is low speed
# would need them swapped. Each packet: start sample, who drove it (H host / D device), rate, bytes.
BEGIN { FS = ","; if (port == "") port = 0 }
NR == 1 {
    for (i = 1; i <= NF; i++) {
        h = $i
        if (h == "usb_dp_in_port" port) cdp = i
        if (h == "usb_dm_in_port" port) cdm = i
        if (h == "usb_oe_port"    port) coe = i
        if (h == "TRIGGER") ctr = i
    }
    next
}
NR == 2 { next }
{
    dp = $cdp + 0; dm = $cdm + 0; oe = $coe + 0
    st = (dp && !dm) ? "J" : (!dp && dm) ? "K" : (!dp && !dm) ? "0" : "1"
    s = st oe
    if ($ctr == 1 && trig == "") trig = n
    if (n > 0 && s == prev) { len[m]++ }
    else { m++; sym[m] = st; drv[m] = oe; len[m] = 1; at[m] = n }
    prev = s; n++
}
END {
    print "samples " n ", trigger at sample " trig
    # Walk the runs: a packet starts with K after idle J, ends with SE0.
    i = 1
    while (i <= m) {
        if (sym[i] != "K") { i++; continue }
        # bit length from the first run (SYNC starts with a single K bit)
        bl = (len[i] > 20) ? 40 : 5
        rate = (bl == 40) ? "LS" : "FS"
        start = at[i]; who = drv[i] ? "H" : "D"
        bits = ""; lvl = "J"
        j = i
        while (j <= m && sym[j] != "0") {
            nb = int(len[j] / bl + 0.5); if (nb < 1) nb = 1
            if (nb > 7) break                                     # longer than bit stuffing allows: idle or a rate change (PRE)
            for (b = 0; b < nb; b++) { bits = bits ((b == 0 && sym[j] != lvl) ? "0" : "1") }
            lvl = sym[j]; j++
        }
        eop = (j <= m && sym[j] == "0") ? len[j] : -1
        # unstuff: drop the 0 after six 1s
        out = ""; ones = 0
        for (b = 1; b <= length(bits); b++) {
            c = substr(bits, b, 1)
            if (ones == 6) { ones = 0; continue }
            out = out c; ones = (c == "1") ? ones + 1 : 0
        }
        hex = ""
        for (b = 1; b + 7 <= length(out); b += 8) {
            v = 0
            for (k = 7; k >= 0; k--) v = v * 2 + substr(out, b + k, 1)
            hex = hex sprintf("%02X ", v)
        }
        printf "%6d %s %s  %s  eop=%d samples%s\n", start, who, rate, hex, eop, (eop < 0 ? " (NO EOP)" : "")
        i = (j <= m && sym[j] == "0") ? j + 1 : ((j > i) ? j : i + 1)
    }
}
