# Read a short fs_usage stdout stream. Emit only structural evidence.
{
    lines++
    if (lines > 200000) next
    if ($1 !~ /^[0-9][0-9]:[0-9][0-9]:[0-9][0-9](\.[0-9]+)?$/) {
        counts["unrecognized-header"]++
        next
    }
    token = $2
    if (token !~ /^(WrData|WrMeta|PgOut|RdData|RdMeta|PgIn|RdChunkCS|WrChunkCS|RdMetaCS|WrMetaCS|RdBgTfCS|WrBgTfCS|RdBgMigrCS|WrBgMigrCS)(\[[AS][A-Z0-9]*\])?$/)
        token = "other-operation"
    counts[token]++
    if (!(token in samples)) {
        samples[token] = "00:00:00.000000 " token
        if ($0 ~ /[[:space:]]D=0x[0-9a-fA-F]+/) samples[token] = samples[token] " D=0xMASKED"
        if ($0 ~ /[[:space:]]B=0x[0-9a-fA-F]+/) samples[token] = samples[token] " B=0xMASKED"
        if ($0 ~ /[[:space:]]\/dev\/r?disk[0-9]/) samples[token] = samples[token] " /dev/diskMASKED"
        if ($0 ~ /[[:space:]][0-9]+\.[0-9]+[[:space:]]+W[[:space:]]/) samples[token] = samples[token] " <elapsed> W"
    }
}
END {
    printf "stdout lines=%d inspected=%d\n", lines, (lines < 200000 ? lines : 200000)
    for (token in counts) printf "%d %s | %s\n", counts[token], token, samples[token]
}
