# Produced-water name screening

The [archived FracFocus script](../scripts/reference/epa/PW_ChemicalCuration.R)
from the [EPA produced-water project](https://github.com/HumanExposure/ProducedWaterChemicalCuration)
screens names before lookup and reviews matches afterwards. This comparison
uses the bundled CONCERT defaults with no overrides. A stop word can raise a
warning, a block pattern can prevent a search, and a strip term can change
the query. These operations have different consequences for an independent
CAS field.

## Term coverage

The combined pattern on lines 469–503 contains 32 distinct strings. The
table groups them by literal overlap with bundled terms, including the
spaces shown in code. It does not measure regular expression equivalence.
The repeated `supplied` counts once. The commented-out `polymer` is excluded.

| Default status | EPA strings | Treatment |
| --- | --- | --- |
| Active block patterns (6) | `cbi`, `conf bus info`, `confid`, `propriet`, `trade secret`, `undiscl` | Keep existing patterns. Whole disclosure names such as “Trade secret” skip name lookup while preserving the separate CAS search. |
| Active stop words (3) | `no reportable`, `not provided`, `unknown` | Keep existing warnings. Skip standalone placeholders such as “No reportable ingredients”. |
| Inactive (3) | `base fluid`, `inerts`, `miscellaneous` | Exclude only whole placeholder names from name lookup. |
| Inactive (3) | `ingredient`, `information`, `supplied` | Recognize complete disclosures such as “Other ingredients”, “Confidential business information” and “Not supplied”. |
| Inactive (8) | `bacteria`, `blend`, `coating`, `materials`, `mixture`, `organisms`, `party`, `surfactant` | Preserve biological, class, composition and product descriptions. A terminal coating can prompt a comparison query. |
| No literal match (2) | `miscelanious`, `propiet` | Skip whole placeholders “Miscelanious” and “Propietary”. |
| No literal match (5) | `discl`, `hazardous`, `listed `, `not `, `other ` | Match complete disclosures such as “Not disclosed”, “No hazardous ingredients”, “Listed below” and “Other ingredients”. |
| No literal match (2) | ` material`, `place ` | Retain the text. A substring alone cannot distinguish a product description from a disclosure. |

The earlier screen on lines 172–183 also covers `tradesecret`, `unavailable`,
`undisclosed` and proprietary or confidential names. CONCERT skips these
standalone placeholders. Broad fragments such as `trade `, `supplied by o`,
`haz` and `%` do not warrant deleting an ingredient. Concentrations may
carry composition evidence. The six exact exclusions on line 251
(`Carrier`, `Ceramic`, `Clay`, `Corn meal`, `Corn starch`, `formal`) remain
subject to normal curation. Some are legitimate materials. No additional
reference lists are enabled.

## Post-lookup checks

“Substrate” is absent from these lists. After a complete exact-name miss,
CONCERT can compare a shorter name without a terminal substrate, carrier or
coating. The original query, descriptor, shorter query and result stay in
the lookup audit. A silica hit alone cannot identify a particular form.

The [regression suite](../tests/testthat/test-produced-water.R) exercises
all 19 name and candidate pairs excluded manually on lines 670–688. The
fixture uses the candidates’ primary CAS numbers. It tests that each
candidate remains available for review. It does not prescribe corrections
to reported CAS numbers. General checks include required elements, conflicts
between hydrocarbon streams and derivatives, and resins versus discrete
compounds. Existing composition and scope safeguards also apply. Missing
formulas, variant counts and product metadata cannot establish a chemical
identity.
