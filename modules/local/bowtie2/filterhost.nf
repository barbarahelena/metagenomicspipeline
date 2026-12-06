nextflow.enable.types = true

process BOWTIE2_FILTERHOST {
    tag run_accession ? "${id}_${run_accession}" : id
    label 'process_high'
    label 'bowtie2'

    input:
    record(id: String, single_end: Boolean, run_accession: String?, fastq: List<Path>)
    index: List<Path>     // the .bt2 files, or [ directory that contains them ]

    output:
    sample = record(
        id: id,
        single_end: single_end,
        run_accession: run_accession,
        fastq: files('*_unmapped*.fastq.gz').toSorted { a, b -> a.name <=> b.name },
        log: file('*.bowtie2.log'),
        stats: file('*.stats')
    )

    topic:
    tuple(task.process, 'bowtie2',  eval('bowtie2 --version 2>&1 | head -n 1 | sed "s/^.*bowtie2-align-s version //; s/ .*//"')) >> 'versions'
    tuple(task.process, 'samtools', eval('samtools --version 2>&1 | sed -n "1s/^samtools //p"')) >> 'versions'
    tuple(task.process, 'pigz',     eval('pigz --version 2>&1 | sed "s/pigz //g"')) >> 'versions'

    script:
    def args       = task.ext.args ?: ""
    def prefix     = task.ext.prefix ?: (run_accession ? "${id}_${run_accession}" : id)
    def reads_args = single_end ? "-U ${fastq[0]}" : "-1 ${fastq[0]} -2 ${fastq[1]}"
    // Keep a pair only when neither mate aligned to the host (SAM flags 4 and 8 set), a single-end
    // read only when it did not align (flag 4). Bowtie2's own --un-conc would also keep the pairs
    // that align discordantly or with one mate only, which are mostly host reads too.
    // 0x900: skip secondary and supplementary records (Bowtie2 writes none without -k).
    // -N: end the mates' names in /1 and /2 (Bowtie2 strips them), so R1 and R2 reads keep distinct
    // names when they are concatenated into one file (MetaPhlAn, HUMAnN).
    def keep       = single_end
        ? "-f 4 -F 0x900 -0 ${prefix}_unmapped.fastq.gz"
        : "-f 12 -F 0x900 -N -1 ${prefix}_unmapped_1.fastq.gz -2 ${prefix}_unmapped_2.fastq.gz -0 /dev/null -s /dev/null"
    // --reorder: write reads in input order whatever the number of threads, so subsampling
    // (which depends on read order) gives the same reads on every run. The BAM is not sorted:
    // samtools fastq needs the mates of a pair next to each other, and keeps that input order.
    """
    INDEX=`find -L ./ -name "*.rev.1.bt2" | sed "s/\\.rev.1.bt2\$//"`
    [ -z "\$INDEX" ] && INDEX=`find -L ./ -name "*.rev.1.bt2l" | sed "s/\\.rev.1.bt2l\$//"`
    [ -z "\$INDEX" ] && echo "Bowtie2 index files not found" 1>&2 && exit 1

    bowtie2 \\
        -x \$INDEX \\
        ${reads_args} \\
        --threads ${task.cpus} \\
        --reorder \\
        ${args} \\
        2> >(tee ${prefix}.bowtie2.log >&2) \\
        | samtools view --threads ${task.cpus} -1 -o ${prefix}.bam -

    samtools stats --threads ${task.cpus} ${prefix}.bam > ${prefix}.stats
    samtools fastq --threads ${task.cpus} ${keep} ${prefix}.bam

    rm ${prefix}.bam
    """

    stub:
    def prefix = task.ext.prefix ?: (run_accession ? "${id}_${run_accession}" : id)
    def create_unmapped = single_end ? "touch ${prefix}_unmapped.fastq.gz" : "touch ${prefix}_unmapped_1.fastq.gz ${prefix}_unmapped_2.fastq.gz"
    """
    ${create_unmapped}
    touch ${prefix}.bowtie2.log
    touch ${prefix}.stats
    """
}
