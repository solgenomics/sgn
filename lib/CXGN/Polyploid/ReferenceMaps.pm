package CXGN::Polyploid::ReferenceMaps;

=head1 NAME

CXGN::Polyploid::ReferenceMaps - published linkage maps that Tools for
polyploids can download for the species of the database

=head1 DESCRIPTION

catalogue() lists the reference maps the tool knows how to obtain and read:
from an R package installed on the server (no download) or from a stable
public address. Each entry says where the file is, which columns hold the
marker, linkage group and cM (and chromosome and base pair when present),
and how to cite it; ploidy_label replaces the number for a species without one
ploidy (sugarcane: aneuploid). The R script R/polyploid/reference_map.R downloads and
normalises the file; the user then stores it as a genetic map.

database_species() finds what the database is for: the configured
preferred_species alone when it is set, otherwise the species of its
accessions by count.

bin/load_reference_maps.pl stores the maps of a species in the database, so
users find them ready; an entry with superseded_by is not loaded.

An entry is only added after its address and layout were checked; the
date is in 'checked'.

=cut

use strict;
use warnings;

my @CATALOGUE = (
    {
        id => 'potato_solcap_b2721',
        name => 'Potato B2721 (Atlantic x B1829-5) SolCAP map',
        species => ['Solanum tuberosum'],
        ploidy => 4,
        population => 'B2721, full-sib family of 156 individuals (Atlantic x B1829-5)',
        parents => 'Atlantic x B1829-5',
        markers => 'SolCAP SNP names (Infinium 8303 / 12K potato SNP arrays), with potato genome v4.03 positions',
        n_markers => 3341, n_groups => 12,
        citation => 'Mollinari M, Garcia AAF (2019) Linkage analysis and haplotype phasing in experimental autopolyploid populations with high ploidy level using hidden Markov models. G3 9:3297-3314.',
        doi => '10.1534/g3.119.400378',
        license => 'GPL-3 (MAPpoly R package data)',
        source => { type => 'mappoly', object => 'solcap.err.map' },
        superseded_by => 'potato_b2721_pereira2021',    # same family, more markers
        checked => '2026-12-23',
    },
    {
        id => 'potato_b2721_pereira2021',
        name => 'Potato B2721 (Atlantic x B1829-5) high-density map',
        species => ['Solanum tuberosum'], ploidy => 4,
        population => 'B2721, full-sib family (Atlantic x B1829-5)', parents => 'Atlantic x B1829-5',
        markers => 'SolCAP SNP names (solcap_snp_ prefix restored), with potato DM v4.03 positions',
        n_markers => 4285, n_groups => 12,
        citation => 'Pereira GS, Mollinari M, Schumann MJ, Clough ME, Zeng ZB, Yencho GC (2021) The recombination landscape and multiple QTL mapping in a Solanum tuberosum cv. Atlantic-derived F1 population. Heredity 126:817-830.',
        doi => '10.1038/s41437-021-00416-x', license => 'published supplementary data (GitHub mmollina/B2721_map)',
        source => { type => 'url', format => 'csv',
                    url => 'https://raw.githubusercontent.com/mmollina/B2721_map/4ea735386e8a9d8164a6f4d9cd2c266ec93ab05b/summary/SFile-S5_complete_linkage_map.csv',
                    columns => { marker => 'Marker Name', group => 'LG', cM => 'Map Position', chrom => 'Ref Chrom', bp => 'Ref Position' },
                    marker_prefix => { pattern => '^c[0-9]+_[0-9]+$', prefix => 'solcap_snp_' } },
        checked => '2026-12-23',
    },
    {
        id => 'potato_diallel_polybreedr',
        name => 'Potato diallel consensus map (5 parents)',
        species => ['Solanum tuberosum'], ploidy => 4,
        population => 'Half-diallel of 5 tetraploid parents (polyBreedR vignette data)',
        markers => 'SolCAP SNP names, with chromosome (chr01...) and base pair',
        n_markers => 10695, n_groups => 12,
        citation => 'Endelman JB, polyBreedR R package (University of Wisconsin potato breeding).',
        license => 'polyBreedR package data (GitHub jendelman/polyBreedR)',
        source => { type => 'url', format => 'csv',
                    url => 'https://raw.githubusercontent.com/jendelman/polyBreedR/91f35d689cba55b89997698b638d97e48dc6885d/inst/vignette_data/diallel_phased_parents.csv' },
        checked => '2026-12-23',
    },
    {
        id => 'potato_diallel_diaqtl',
        name => 'Potato 3-parent diallel map (W6511-1R, Villetta Rose, W9914-1R)',
        species => ['Solanum tuberosum'], ploidy => 4,
        population => 'Half-diallel of W6511-1R, Villetta Rose and W9914-1R (diaQTL vignette data)',
        markers => 'SolCAP SNP names, with potato DM v4.03 positions',
        n_markers => 5334, n_groups => 12,
        citation => 'Amadeu RR, Munoz PR, Zheng C, Endelman JB (2021) QTL mapping in outbred tetraploid (and diploid) diallel populations. Genetics 219:iyab124.',
        doi => '10.1093/genetics/iyab124', license => 'GPL-3 (diaQTL R package data)',
        source => { type => 'url', format => 'csv',
                    url => 'https://raw.githubusercontent.com/jendelman/diaQTL/9526a6d991074822b638f6673a16c100c8cdf242/inst/vignette_data/potato_phased_parents.csv' },
        checked => '2026-12-28',
    },
    {
        id => 'sweetpotato_bt_mollinari2020',
        name => 'Sweetpotato BT map (Beauregard x Tanzania)',
        species => ['Ipomoea batatas'], ploidy => 6,
        population => 'BT, full-sib family of 311 individuals (Beauregard x Tanzania)', parents => 'Beauregard x Tanzania',
        markers => 'GBS markers named after their I. trifida / I. triloba positions (e.g. Tf_Tl_S1_29275_S1_1326265): the I. trifida chromosome and position are read from the name, so DArTag and other VCFs on I. trifida are placed by position',
        n_markers => 30684, n_groups => 15,
        citation => 'Mollinari M, Olukolu BA, Pereira GS, Khan A, Gemenet D, Yencho GC, Zeng ZB (2020) Unraveling the hexaploid sweetpotato inheritance using ultra-dense multilocus mapping. G3 10:281-292.',
        doi => '10.1534/g3.119.400620', license => 'published data (GitHub mmollina/sweetpotato_mid_density_genotyping_platform)',
        source => { type => 'url', format => 'rda', object => 'maps',
                    url => 'https://raw.githubusercontent.com/mmollina/sweetpotato_mid_density_genotyping_platform/4ad7c9ed26b49c1d4045f9a8eb25cf917bb75724/Mollinari_et_al_2020_BT_map.rda',
                    name_regex => '^Tf_(?:Tl_)?S([0-9]+)_([0-9]+)' },
        checked => '2026-12-23',
    },
    {
        id => 'alfalfa_dartag_zhao2023',
        name => 'Alfalfa I195 x F1-85-209 joint F1 and backcross map',
        species => ['Medicago sativa'], ploidy => 4,
        population => 'F1 and backcross families of I195 x F1-85-209',
        markers => 'Alfalfa DArTag panel IDs (e.g. Alf_918_SNP1), with chromosome and position',
        n_markers => 1791, n_groups => 8,
        citation => 'Zhao D, Mejia-Guerra MK, Mollinari M, Samac D, Irish B, Heller-Uszynska K, Beil CT, Sheehan MJ (2023) A public mid-density genotyping platform for alfalfa (Medicago sativa L.). Genetic Resources 4:55-63.',
        doi => '10.46265/genresj.EMOR6509', license => 'published data (GitHub mmollina/alfalfa_mid_density_genotyping_platform)',
        source => { type => 'url', format => 'rda', object => 'MAPs',
                    url => 'https://raw.githubusercontent.com/mmollina/alfalfa_mid_density_genotyping_platform/e6c6dc169d91216a3c53f9ae9cec463a124b493d/joint_map/BC_F1_alfalfa_map.rda' },
        checked => '2026-12-23',
    },
    {
        id => 'strawberry_camarosa_hardigan2020',
        name => 'Strawberry Camarosa parental map (FanaSNP array)',
        species => ['Fragaria x ananassa', 'Fragaria ananassa'], ploidy => 8,
        population => 'Camarosa x Del Norte, Camarosa parental map', parents => 'Camarosa x Del Norte',
        markers => 'Affymetrix FanaSNP / IStraw IDs (AX-...), with Camarosa v1 (Fvb) positions; 30 subgenome groups LG1-1 ... LG7-4 (6-2 and 6-4 in two parts)',
        n_markers => 9051, n_groups => 30,
        citation => 'Hardigan MA, Feldmann MJ, Lorant A, et al. (2020) Genome synteny has been conserved among the octoploid progenitors of cultivated strawberry over millions of years of evolution. Front Plant Sci 10:1789.',
        doi => '10.3389/fpls.2019.01789', license => 'CC0 (Zenodo 4945294, data doi 10.25338/B8R31Q)',
        source => { type => 'url', format => 'zip', member => 'Dataset_S1\\.xlsx$', sheet => 'map.camarosa.FanaSNP',
                    url => 'https://zenodo.org/api/records/4945294/files/genetic_maps.xlsx.zip/content',
                    columns => { marker => 'Marker ID', group => 'Group', cM => 'cM', chrom => 'Chr', bp => 'Pos' } },
        checked => '2026-12-23',
    },
    {
        id => 'strawberry_delnorte_hardigan2020',
        name => 'Beach strawberry Del Norte parental map (FanaSNP array)',
        species => ['Fragaria chiloensis'], ploidy => 8,
        population => 'Camarosa x Del Norte, Del Norte parental map (182 individuals)', parents => 'Camarosa x Del Norte',
        markers => 'Affymetrix FanaSNP / IStraw IDs (AX-...), with Camarosa v1 (Fvb) positions; 28 subgenome groups LG1-1 ... LG7-4',
        n_markers => 2325, n_groups => 28,
        citation => 'Hardigan MA, Feldmann MJ, Lorant A, et al. (2020) Genome synteny has been conserved among the octoploid progenitors of cultivated strawberry over millions of years of evolution. Front Plant Sci 10:1789.',
        doi => '10.3389/fpls.2019.01789', license => 'CC0 (Zenodo 4945294, data doi 10.25338/B8R31Q)',
        source => { type => 'url', format => 'zip', member => 'Dataset_S1\\.xlsx$', sheet => 'map.delnorte.FanaSNP',
                    url => 'https://zenodo.org/api/records/4945294/files/genetic_maps.xlsx.zip/content',
                    columns => { marker => 'Marker ID', group => 'Group', cM => 'cM', chrom => 'Chr', bp => 'Pos' } },
        checked => '2026-12-31',
    },
    {
        id => 'strawberry_pi552277_hardigan2020',
        name => 'Fragaria virginiana PI552277 parental map (FanaSNP array)',
        species => ['Fragaria virginiana'], ploidy => 8,
        population => 'PI552277 x PI612493, PI552277 parental map', parents => 'PI552277 x PI612493',
        markers => 'Affymetrix FanaSNP / IStraw IDs (AX-...), with Camarosa v1 (Fvb) positions; 28 subgenome groups LG1-1 ... LG7-4',
        n_markers => 1767, n_groups => 28,
        citation => 'Hardigan MA, Feldmann MJ, Lorant A, et al. (2020) Genome synteny has been conserved among the octoploid progenitors of cultivated strawberry over millions of years of evolution. Front Plant Sci 10:1789.',
        doi => '10.3389/fpls.2019.01789', license => 'CC0 (Zenodo 4945294, data doi 10.25338/B8R31Q)',
        source => { type => 'url', format => 'zip', member => 'Dataset_S1\\.xlsx$', sheet => 'map.PI552277.FanaSNP',
                    url => 'https://zenodo.org/api/records/4945294/files/genetic_maps.xlsx.zip/content',
                    columns => { marker => 'Marker ID', group => 'Group', cM => 'cM', chrom => 'Chr', bp => 'Pos' } },
        checked => '2026-12-31',
    },
    {
        id => 'strawberry_pi612493_hardigan2020',
        name => 'Fragaria virginiana PI612493 parental map (FanaSNP array)',
        species => ['Fragaria virginiana'], ploidy => 8,
        population => 'PI552277 x PI612493, PI612493 parental map', parents => 'PI552277 x PI612493',
        markers => 'Affymetrix FanaSNP / IStraw IDs (AX-...), with Camarosa v1 (Fvb) positions; 28 subgenome groups LG1-1 ... LG7-4',
        n_markers => 1844, n_groups => 28,
        citation => 'Hardigan MA, Feldmann MJ, Lorant A, et al. (2020) Genome synteny has been conserved among the octoploid progenitors of cultivated strawberry over millions of years of evolution. Front Plant Sci 10:1789.',
        doi => '10.3389/fpls.2019.01789', license => 'CC0 (Zenodo 4945294, data doi 10.25338/B8R31Q)',
        source => { type => 'url', format => 'zip', member => 'Dataset_S1\\.xlsx$', sheet => 'map.PI612493.FanaSNP',
                    url => 'https://zenodo.org/api/records/4945294/files/genetic_maps.xlsx.zip/content',
                    columns => { marker => 'Marker ID', group => 'Group', cM => 'cM', chrom => 'Chr', bp => 'Pos' } },
        checked => '2026-12-31',
    },
    {
        id => 'strawberry_reikou_nagano2017',
        name => 'Strawberry Reikou S1 map (IStraw90 array)',
        species => ['Fragaria x ananassa', 'Fragaria ananassa'], ploidy => 8,
        population => 'S1 family of Reikou (selfed)', parents => 'Reikou selfed',
        markers => 'Affymetrix IStraw90 probe IDs (AX-...): placed by name; the SSR loci, without a probe ID, are left out; 31 groups 1A ... 7BIII',
        n_markers => 11002, n_groups => 31,
        citation => 'Nagano S, Shirasawa K, Hirakawa H, Maeda F, Ishikawa M, Isobe SN (2017) Discrimination of candidate subgenome-specific loci by linkage map construction with an S1 population of octoploid strawberry (Fragaria x ananassa). BMC Genomics 18:374.',
        doi => '10.1186/s12864-017-3762-y', license => 'CC-BY 4.0',
        source => { type => 'url', format => 'xlsx', skip => 2, missing => '-',
                    url => 'https://static-content.springer.com/esm/art%3A10.1186%2Fs12864-017-3762-y/MediaObjects/12864_2017_3762_MOESM3_ESM.xlsx',
                    columns => { marker => 'Probe ID', group => 'LG', cM => 'position' } },
        checked => '2026-12-31',
    },
    {
        id => 'blueberry_firmness_cappai2020',
        name => 'Blueberry Sweetcrisp x Indigocrisp map',
        species => ['Vaccinium corymbosum'], ploidy => 4,
        population => 'Full-sib family of 237 individuals (Sweetcrisp x Indigocrisp)', parents => 'Sweetcrisp x Indigocrisp',
        markers => 'SNPs named by their position on the Draper assembly: 4_12345 is VaccDscaff4, 12345 bp',
        n_markers => 11292, n_groups => 12,
        citation => 'Cappai F, Amadeu RR, Benevenuto J, et al. (2020) High-resolution linkage map and QTL analyses of fruit firmness in autotetraploid blueberry. Front Plant Sci 11:562171.',
        doi => '10.3389/fpls.2020.562171', license => 'CC-BY 4.0 (Figshare 13239935)',
        source => { type => 'url', format => 'xlsx', name_regex => '^([0-9]+)_([0-9]+)$',
                    url => 'https://ndownloader.figshare.com/files/25499234',
                    columns => { marker => 'SNP', group => 'LG', cM => 'Position' } },
        checked => '2026-12-31',
    },
    {
        id => 'blueberry_diploid_qi2021',
        name => 'Diploid blueberry F1#10 x W85-23 map',
        species => ['Vaccinium corymbosum'], ploidy => 2,
        population => 'Interspecific pseudo-backcross: (V. darrowii Fla4B x diploid V. corymbosum W85-20) x diploid V. corymbosum W85-23', parents => 'F1#10 x W85-23',
        markers => 'SNPs named by scaffold of a diploid assembly (s0032p44585): placed by name only',
        warning => 'Diploid map, with markers named by the scaffolds of a diploid assembly: genotypes on the tetraploid Draper genome do not match it.',
        n_markers => 17486, n_groups => 12,
        citation => 'Qi X, Ogden EL, Bostan H, et al. (2021) High-density linkage map construction and QTL identification in a diploid blueberry mapping population. Front Plant Sci 12:692628.',
        doi => '10.3389/fpls.2021.692628', license => 'CC-BY 4.0 (Figshare 14816325)',
        source => { type => 'url', format => 'xlsx', skip => 2,
                    url => 'https://ndownloader.figshare.com/files/28520160',
                    columns => { marker => 'SNP ID', group => 'LG', cM => 'Genetic position' } },
        checked => '2026-12-31',
    },
    {
        id => 'sweetpotato_xushu18_shirasawa2017',
        name => 'Sweetpotato Xushu 18 S1 map',
        species => ['Ipomoea batatas'], ploidy => 6,
        population => 'S1 family of 142 individuals (Xushu 18 selfed)', parents => 'Xushu 18 selfed',
        markers => 'ddRAD SNPs named by Ipomoea trifida Itr_r1.0 scaffold and position (Itr_sc000310.1_237861)',
        warning => 'One group for each homolog (96 groups, not 15), with markers on the scaffolds of Itr_r1.0: use it for viewing, or with genotypes on the same scaffolds.',
        n_markers => 28087, n_groups => 96,
        citation => 'Shirasawa K, Tanaka M, Takahata Y, et al. (2017) A high-density SNP genetic map consisting of a complete set of homologous groups in autohexaploid sweetpotato (Ipomoea batatas). Sci Rep 7:44207.',
        doi => '10.1038/srep44207', license => 'CC-BY 4.0',
        source => { type => 'url', format => 'xls', sheet => 'TableS3', skip => 1,
                    url => 'https://static-content.springer.com/esm/art%3A10.1038%2Fsrep44207/MediaObjects/41598_2017_BFsrep44207_MOESM109_ESM.xls',
                    columns => { marker => 'SNP ID', group => 'Linkage group', cM => 'Map position (cM)', chrom => 'Scaffold (Itr_r1.0)', bp => 'Scaffold position (bp)' } },
        checked => '2026-12-31',
    },
    {
        id => 'sugarcane_q165_aitken2014',
        name => 'Sugarcane Q165 map',
        species => ['Saccharum hybrid', 'Saccharum officinarum'], ploidy_label => 'aneuploid',
        population => 'Q165 x IJ76-514 (227 individuals), Q165 parental map', parents => 'Q165 x IJ76-514',
        markers => 'DArT, AFLP, SSR, RFLP and SNP names of the paper: placed by name; groups are homology group-linkage group (1-8 is LG8 of HG1)',
        warning => 'Sugarcane is aneuploid (the number of copies differs between chromosomes): use this map for viewing and comparison, not to build a MAPpoly map.',
        n_markers => 2227, n_groups => 146,
        citation => 'Aitken KS, McNeil MD, Hermann S, et al. (2014) A comprehensive genetic map of sugarcane that provides enhanced map coverage and integrates high-throughput Diversity Array Technology (DArT) markers. BMC Genomics 15:152.',
        doi => '10.1186/1471-2164-15-152', license => 'CC-BY 2.0',
        source => { type => 'url', format => 'xlsx', layout => 'group_blocks',
                    url => 'https://static-content.springer.com/esm/art%3A10.1186%2F1471-2164-15-152/MediaObjects/12864_2013_7014_MOESM1_ESM.xlsx' },
        checked => '2026-12-31',
    },
    {
        id => 'peanut_tifrunner_gtc20',
        name => 'Peanut Tifrunner x GT-C20 map',
        species => ['Arachis hypogaea'], ploidy => 4,
        population => 'Tifrunner x GT-C20 RIL population', parents => 'Tifrunner x GT-C20',
        markers => 'SNPs named chromosome_position (e.g. A01_859822): placed by position on the Tifrunner assembly',
        n_markers => 8883, n_groups => 20,
        citation => 'Agarwal G, Clevenger J, Pandey MK, et al. (2018) High-density genetic map using whole-genome resequencing for fine mapping and candidate gene discovery for disease resistance in peanut. Plant Biotechnol J 16:1954-1967.',
        doi => '10.1111/pbi.12930', license => 'LegumeInfo data store (open)',
        source => { type => 'url', format => 'gz',
                    url => 'https://data.legumeinfo.org/Arachis/hypogaea/maps/Tifrunner_x_GT-C20.map.Agarwal_Clevenger_2018/arahy.Tifrunner_x_GT-C20.map.Agarwal_Clevenger_2018.mrk.tsv.gz' },
        checked => '2026-12-23',
    },
    {
        id => 'apple_iglmap',
        name => 'Apple integrated genetic linkage map (iGLMap)',
        species => ['Malus domestica', 'Malus x domestica'], ploidy => 2,
        population => '21 full-sib families (FruitBreedomics / RosBREED)',
        markers => 'Illumina 20K apple SNP array names (SNP_FB_..., SNP_RB_...)',
        n_markers => 15403, n_groups => 17,
        citation => 'Di Pierro EA, Gianfranceschi L, Di Guardo M, et al. (2016) A high-density, multi-parental SNP genetic map on apple validates a new mapping approach for outcrossing species. Hortic Res 3:16057.',
        doi => '10.1038/hortres.2016.57', license => 'CC-BY 4.0',
        source => { type => 'url', format => 'xls', skip => 2,
                    url => 'https://static-content.springer.com/esm/art%3A10.1038%2Fhortres.2016.57/MediaObjects/41438_2016_BFhortres201657_MOESM88_ESM.xls',
                    columns => { marker => 'Original_Locus_Name (Bianco et al. 2014)', group => 'LG-gen', cM => 'cM' } },
        checked => '2026-12-23',
    },
    {
        id => 'cassava_icgmc_2015',
        name => 'Cassava ICGMC composite map',
        species => ['Manihot esculenta'], ploidy => 2,
        population => 'Composite of 10 mapping populations (International Cassava Genetic Map Consortium)',
        markers => 'Markers named by their position on the old cassava v4/v5 scaffolds (scaffold08873:231922): genotypes on the v6/v8 chromosome assemblies do not match them; use it for reference and viewing, or with genotypes on the same scaffolds',
        warning => 'Markers are named by position on the old v4/v5 scaffolds: genotypes on the v6 or v8 chromosomes do not match this map.',
        n_markers => 11884, n_groups => 18,
        citation => 'International Cassava Genetic Map Consortium (2015) High-resolution linkage map and chromosome-scale genome assembly for cassava (Manihot esculenta Crantz) from 10 populations. G3 5:133-144.',
        doi => '10.1534/g3.114.015008', license => 'Cassavabase public FTP',
        source => { type => 'url', format => 'gz', header => 0, sep => 'tab',
                    col_names => [qw(linkage_group marker position_cM method)], name_regex => '^(scaffold[0-9]+):([0-9]+)$',
                    url => 'https://cassavabase.org/ftp/maps/cgmc.consensusV1.map.gz' },
        checked => '2026-12-23',
    },
);

sub catalogue { return [ map { { %$_ } } @CATALOGUE ]; }

sub entry {
    my ($class, $id) = @_;
    my ($e) = grep { $_->{id} eq ($id // '') } @CATALOGUE;
    return $e ? { %$e } : undef;
}

=head2 species_warning($species, $ploidy, $workflow)

What to tell the user when the species does not follow the model of the
workflow at this ploidy (linkage_qtl or gwas); undef when there is nothing.

=cut

sub species_warning {
    my ($class, $species, $ploidy, $workflow) = @_;
    $species //= '';
    if ($species =~ /\b(?:Saccharum|sugarcane)\b/i) {
        return $workflow eq 'gwas'
            ? 'Sugarcane is aneuploid: the number of copies differs between chromosomes. One ploidy for all markers is an approximation, so take the dosage effects with care.'
            : 'Sugarcane is aneuploid: the number of copies differs between chromosomes. MAPpoly and the QTL tools assume one even ploidy for the whole genome, so this map and its QTL are not reliable.';
    }
    if ($workflow eq 'linkage_qtl' && ($ploidy // 0) > 2 && $species =~ /\b(?:Fragaria|strawberry)\b/i) {
        return "Strawberry is octoploid, but its chromosomes pair mostly as in a diploid. MAPpoly at ploidy $ploidy assumes that all the copies pair with each other: "
            . 'use subgenome-specific markers with diploid calls (0/0, 0/1, 1/1) and ploidy 2.';
    }
    return;
}

=head2 database_species($dbh, $preferred)

[{ species, n_accessions, preferred }]: the preferred species of the
configuration alone when it is set (the site says what it is for, whatever
test or legacy accessions it holds); otherwise the accession species by
number of accessions.

=cut

sub database_species {
    my ($class, $dbh, $preferred) = @_;
    if ($preferred && $preferred =~ /\S/) {
        $preferred =~ s/^\s+|\s+$//g;
        my ($n) = $dbh->selectrow_array(
            "SELECT count(*) FROM stock s JOIN organism o ON o.organism_id = s.organism_id
               JOIN cvterm t ON t.cvterm_id = s.type_id AND t.name = 'accession'
              WHERE NOT s.is_obsolete AND lower(o.species) = lower(?)", undef, $preferred);
        return [ { species => $preferred, n_accessions => ($n // 0) + 0, preferred => 1 } ];
    }
    my $rows = $dbh->selectall_arrayref(
        "SELECT o.species, count(*) FROM stock s JOIN organism o ON o.organism_id = s.organism_id
           JOIN cvterm t ON t.cvterm_id = s.type_id AND t.name = 'accession'
          WHERE NOT s.is_obsolete GROUP BY o.species ORDER BY 2 DESC LIMIT 20") || [];
    return [ map { { species => $_->[0], n_accessions => $_->[1] + 0, preferred => 0 } } grep { defined $_->[0] } @$rows ];
}

=head2 shown($setting, $catalogue_id)

1 if a stored map may be offered: $setting is polyploid_reference_maps of
the configuration, catalogue ids or species names separated by commas (an
array ref if the key is given several times); empty shows every map. A map
without catalogue_id (uploaded by a user) is always offered.

=cut

sub shown {
    my ($class, $setting, $catalogue_id) = @_;
    return 1 if !defined $catalogue_id || $catalogue_id eq '';
    my %want = map { lc($_) => 1 } grep { $_ ne '' } map { s/^\s+|\s+$//gr } map { split /,/ } grep { defined } ref $setting ? @$setting : ($setting);
    return 1 if !%want;
    my ($e) = grep { $_->{id} eq $catalogue_id } @CATALOGUE;
    return (grep { $want{ lc($_) } } $catalogue_id, $e ? @{ $e->{species} } : ()) ? 1 : 0;
}

=head2 for_species(\@species)

The catalogue with match => 'species' (same binomial), 'genus' or '' for
each entry, best matches first.

=cut

sub _genus { my $s = lc(shift // ''); $s =~ s/^\s+//; return (split /\s+/, $s)[0] // ''; }
sub _binomial { my @w = split /\s+/, lc(shift // ''); return join(' ', grep { $_ ne 'x' && $_ ne "\x{d7}" } @w[0 .. ($#w < 2 ? $#w : 2)]); }

sub for_species {
    my ($class, $species) = @_;
    my %sp = map { _binomial($_) => 1 } @{ $species || [] };
    my %gen = map { _genus($_) => 1 } @{ $species || [] };
    my @out;
    foreach my $e (@CATALOGUE) {
        my $m = (grep { $sp{ _binomial($_) } } @{ $e->{species} }) ? 'species'
              : (grep { $gen{ _genus($_) } } @{ $e->{species} }) ? 'genus' : '';
        push @out, { %$e, match => $m };
    }
    my %rank = (species => 0, genus => 1, '' => 2);
    return [ sort { $rank{ $a->{match} } <=> $rank{ $b->{match} } || $a->{name} cmp $b->{name} } @out ];
}

1;
