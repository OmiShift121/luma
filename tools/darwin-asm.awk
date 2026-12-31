# LLVM's Intel parser treats a forward label as a memory operand and
# rejects two labels in one instruction. Name each local distance with
# .set, then mark immediate operands explicitly. Keep address offsets
# inside brackets as displacements. GNU as needs no conversion.
function emit_line(line,    prefix, expr, suffix, symbol) {
    while (match(line, /\.L[[:alnum:]_]+[ \t]*-[ \t]*\.L[[:alnum:]_]+/)) {
        prefix = substr(line, 1, RSTART - 1)
        if (prefix ~ /[#"]/ || prefix ~ /^[ \t]*\./) break
        expr = substr(line, RSTART, RLENGTH)
        suffix = substr(line, RSTART + RLENGTH)
        symbol = "Lluma_distance_" ++count
        print ".set " symbol ", " expr
        if (prefix !~ /\[[^]]*$/) symbol = "offset " symbol
        line = prefix symbol suffix
    }
    print line
}
function process_file(path,    ln, inc) {
    while ((getline ln < path) > 0) {
        if (ln ~ /^[ \t]*\.include[ \t]+"[^"]+"[ \t]*$/) {
            inc = ln
            sub(/^[ \t]*\.include[ \t]+"/, "", inc)
            sub(/"[ \t]*$/, "", inc)
            if (inc !~ /blob\.inc$/ && inc !~ /defs\.inc$/ && inc !~ /version\.inc$/) {
                process_file(inc)
                continue
            }
        }
        emit_line(ln)
    }
    close(path)
}
{
    if ($0 ~ /^[ \t]*\.include[ \t]+"[^"]+"[ \t]*$/) {
        inc = $0
        sub(/^[ \t]*\.include[ \t]+"/, "", inc)
        sub(/"[ \t]*$/, "", inc)
        if (inc !~ /blob\.inc$/ && inc !~ /defs\.inc$/ && inc !~ /version\.inc$/) {
            process_file(inc)
            next
        }
    }
    emit_line($0)
}
