nextflow.enable.types = true

process SUBSAMPLING {
    tag id
    label 'seqkit'
    label 'error_retry'

    input:
    record(id: String, single_end: Boolean, fastq: List<Path>)
    subsamplelevel: Integer   // number of reads (pairs) to keep

    output:
    sample = record(
        id: id,
        single_end: single_end,
        fastq: files('*_subsampled.fastq.gz').toSorted { a, b -> a.name <=> b.name },
        readcount: file('*_readcount.txt')
    )

    topic:
    tuple(task.process, 'seqkit', eval('seqkit version | sed "s/seqkit v//"')) >> 'versions'

    script:
    def prefix  = task.ext.prefix ?: id
    def outputs = single_end ? [ "${prefix}_subsampled.fastq.gz" ] : [ "${prefix}_1_subsampled.fastq.gz", "${prefix}_2_subsampled.fastq.gz" ]
    // R1 and R2 are sampled at the same time; each file gets a reading and a writing seqkit
    def threads  = Math.max(1, (single_end ? task.cpus : task.cpus.intdiv(2)).intdiv(2))
    def keep_all = (0..<fastq.size()).collect { i -> "ln -s ${fastq[i]} ${outputs[i]}" }.join('\n        ')
    // The same seed for R1 and R2 keeps the pairs in sync. awk keeps the first <level> reads (4 lines each)
    // and reads its input to the end: 'seqkit head' would stop reading early and break the pipe.
    // Same method, seed and proportion as osmoflow's SEQKIT_SAMPLE: from the same reads, both
    // pipelines keep the same subsample.
    def sample   = (0..<fastq.size()).collect { i ->
        "seqkit sample -p \$proportion -s 42 -j ${threads} ${fastq[i]} 2> sample_${i + 1}.log \\\n" +
        "            | awk 'NR <= ${4L * subsamplelevel}' \\\n" +
        "            | seqkit seq -j ${threads} --compress-level 1 -o ${outputs[i]} &\n" +
        "        pids=\"\$pids \$!\""
    }.join('\n        ')
    """
    reads_in=\$(seqkit stats -T -j ${task.cpus} ${fastq[0]} | awk 'NR==2 {print \$4}')

    if [ "\$reads_in" -le ${subsamplelevel} ]; then
        # No more reads than the subsample level: keep them all
        ${keep_all}
        reads_out=\$reads_in
    else
        # One pass: sample a proportion a little above level / reads_in (5 standard deviations,
        # so it practically always yields enough reads), then keep the first <level> of them
        proportion=\$(awk -v n=${subsamplelevel} -v t=\$reads_in 'BEGIN { p = (n + 5 * sqrt(n) + 10) / t; if (p > 1) p = 1; printf "%.8f", p }')
        pids=""
        ${sample}
        for pid in \$pids; do wait \$pid || exit 1; done

        sampled=\$(grep -o '[0-9][0-9]* sequences outputted' sample_1.log | cut -d' ' -f1)
        reads_out=\$(( sampled < ${subsamplelevel} ? sampled : ${subsamplelevel} ))
    fi

    echo "Reads in : \$reads_in"   >  ${prefix}_readcount.txt
    echo "Reads out : \$reads_out" >> ${prefix}_readcount.txt
    """

    stub:
    def prefix = task.ext.prefix ?: id
    """
    touch ${prefix}_readcount.txt
    ${single_end ? "touch ${prefix}_subsampled.fastq.gz" : "touch ${prefix}_1_subsampled.fastq.gz ${prefix}_2_subsampled.fastq.gz"}
    """
}
