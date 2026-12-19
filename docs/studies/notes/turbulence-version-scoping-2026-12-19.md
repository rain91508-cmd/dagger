# TURBULENCE version scoping — verified 2026-12-19

Correction to the page's TURBULENCE correction. The page currently
states flatly "+17.6%, not +20.4%". That overstates it. Scope the
numbers by version instead, everywhere they appear (corrections
table row for TURBULENCE, TURBULENCE section, summary/headlines):

- CAL / DATE 2023 version (body-verified from the DATE full text):
  TURBULENCE improves performance by +17.6% geomean at scheduling
  width 8 and consumes −6.1% energy on average vs the baseline GPU
  (GPGPU-Sim 4.0.1, RTX 2060 configuration).
  DOI 10.1109/LCA.2023.3289317 (CAL, vol.23(2) pp.175–178).

- IEICE extended journal version (ABSTRACT-verified only, body
  still not obtained): Matsuo, Koizumi, Irie, Sakai, Shioya,
  "Enhancing GPU Performance Through Complexity-Effective
  Out-of-Order Execution Using Distance-Based ISA", IEICE Trans.
  Inf. & Syst., Vol. E108-D, No. 6, pp. 558–569, June 2025,
  DOI 10.1587/transinf.2024EDP7203. Its abstract, read on J-STAGE
  on 2026-12-19, states verbatim: "Simulation results show that
  TURBULENCE improves performance by 20.4% while reducing energy
  consumption over an existing GPU." No energy percentage is
  given in the abstract.
  Source: https://www.jstage.jst.go.jp/article/transinf/E108.D/6/E108.D_2024EDP7203/_article

So: the initial report's +20.4% traces to the IEICE extended
version's abstract — it is a real claim from a primary source,
for a (presumably expanded/different) evaluation whose body we
have not read. The +17.6% / −6.1% pair is the body-verified
CAL/DATE result. Present both, labelled by version and by
verification level (body-verified vs abstract-only). Do NOT
present +20.4% as body-verified, and do NOT present it as an
error. The two versions may differ in configuration/benchmarks;
without the IEICE body we cannot say why they differ — say
exactly that.

Status of the IEICE paper therefore changes from "not obtained"
to "abstract obtained and verified on J-STAGE; full text / body
still not obtained". CoDA (10.1007/978-3-032-35248-4_10) remains
fully not obtained.
