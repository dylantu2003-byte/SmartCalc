# Algebra solver: stress test and expansion report

## How it was tested

- **273 problems** in `ci/Stress/cases.txt`, in six tiers from easy to hard. Tier 6 covers the new topics.
- Every answer is checked against **SymPy**.
- Each failure is logged with the input, the expected answer, SmartCalc's answer and one of these types, from most to least severe:

  | Type | Meaning |
  |---|---|
  | crash | the solver failed |
  | timeout | it took more than 10 s |
  | wrong | the answer is wrong |
  | unsupported | the solver said it can't do it |
  | inexact | it gave a decimal where an exact fraction or root was expected |
- The checker also requires:
  - "No solution" and "All real numbers" exactly when SymPy agrees
  - complex answers written as a + bi
  - factored, divided, expanded or condensed forms when the problem asks for them
- It runs on every push in the `stress` job of `.github/workflows/logic.yml`. Results are in the `stress-report` artifact (`report.md`, `results.json`).
- **Before** is the unchanged solver's saved answers (`baseline.json`), graded again with the final checker so the comparison is fair.

## Pass rate per tier

| Tier | Cases | Before | After |
|---|---|---|---|
| 1. Linear | 30 | 100% | **100%** |
| 2. Quadratics (irrational and complex roots) | 33 | 100% | **100%** |
| 3. Polynomials, degree 3+, and rational equations | 37 | 92% | **100%** |
| 4. Radical, absolute value, exponential, log | 39 | 69% | **100%** |
| 5. Systems, inequalities, parameters | 47 | 87% | **100%** |
| 6. Matrices and determinants | 12 | 0% | **100%** |
| 6. Complex numbers | 10 | 20% | **100%** |
| 6. Polynomial division and factoring | 11 | 73% | **100%** |
| 6. Partial fractions | 6 | 0% | **100%** |
| 6. Sequences and series | 11 | 0% | **100%** |
| 6. Log and exponent rules | 13 | 54% | **100%** |
| 6. Conic sections | 9 | 0% | **100%** |
| 6. Functions (composition, inverse, domain, range) | 15 | 33% | **100%** |
| **Total** | **273** | **68% (187)** | **100% (273)** |

- After the changes there are no crashes or timeouts, and all 273 answers come with worked steps.
- The 577 logic tests pass. That includes the 489 that passed before, so nothing regressed.

## What was fixed, most severe first

### Wrong answers
- `√(2x + 3) − √(x + 1) = 1` lost the answer x = −1 and gave only x ≈ 3. Equations with two square roots are now solved exactly, giving x = −1 or x = 3.

### Decimals where an exact answer exists (tiers 3 and 4)
- Roots like ±√2 from factored polynomials: x³ − x² − 2x + 2 = 0 gives x = ±√2 or x = 1.
- x⁴ + bx² + c is solved as a quadratic in x².
- Exponential equations give log forms: 5ˣ = 12 gives x = log₅(12), and ln(x) = 3 gives x = e³.
- u = bˣ substitution: e²ˣ − 3eˣ + 2 = 0 gives x = 0 or x = ln(2), and 4ˣ − 2ˣ⁺¹ − 8 = 0 gives x = 2.
- |x² − 4| = 3 gives x = ±√7 or x = ±1, and |x| = 2x − 3 is split into cases (x = 3).

### Unsupported (tier 5)
- Rational inequalities with a sign chart: (x − 1)/(x + 2) ≤ 0 gives −2 < x ≤ 1, and 1/x > 2 gives 0 < x < 1/2.
- The quadratic formula with letters: ax² + bx + c = 0.
- Letters in exponents: solving a = p(1 + r)ⁿ for n gives n = ln(a/p)/ln(r + 1).

### New topics (tier 6)
Each topic shows its working step by step.

| Topic | What it does | Example |
|---|---|---|
| Matrices | `[[1, 2], [3, 4]]` or `[1, 2; 3, 4]`; + − ×, scalar multiples, powers, det, inverse, transpose, trace | 3×3 det by cofactor expansion; inverse by row reduction, one step per column; "No inverse" when det = 0 |
| Complex numbers | a + bi arithmetic: FOIL, dividing by the conjugate, powers of i in a cycle of 4, √(−16) = 4i, modulus, conjugate | (4 + 2i)/(3 − i) = 1 + i |
| Long division | ÷ between polynomials, "divide A by B", "remainder when A is divided by B"; also notes the remainder theorem | (2x³ + 3x² − x + 5) ÷ (x + 2) = 2x² − x + 1 + 3/(x + 2) |
| Partial fractions | Linear, repeated and x² factors; divides improper fractions first; cover-up method when it applies, otherwise matching coefficients | (2x² + 3)/(x³ + x) = 3/x − x/(x² + 1) |
| Sequences and series | nth term (arithmetic, geometric, quadratic), kth term, sum of the first n terms, infinite geometric sums (or "diverges"), Σ from k = a to b, given a₁ with d or r | sum of 6, 4, 8/3, … = 18 |
| Log rules | Expand with the quotient, product and power rules; condense into one log; works out number parts like log₂(8) = 3 | log(x²y/z) = 2log(x) + log(y) − log(z) |
| Conic sections | Completes the square and names circle, ellipse, hyperbola or parabola; gives center and radius, a and b, vertices, foci, asymptotes, focus and directrix | 4x² + 9y² − 16x + 18y − 11 = 0 is an ellipse with center (2, −1), a = 3, b = 2 |
| Domain and range | Domain from bottoms ≠ 0, even roots ≥ 0 and logs > 0. Range for polynomials, (ax + b)/(cx + d), and shifted or scaled √, ∛, \|…\|, log, bˣ and 1/u | Domain of √(x + 4)/(x − 1): x ≥ −4 and x ≠ 1 |

Composition and inverses already worked; their stress cases passed before these changes.

### Checker fixes (not counted as solver changes)
- The checker now reads "2log(x)" as base 10.
- It skips points like (±√5, 0) instead of erroring.
- It reads the radius from the answer only.
- It requires a + bi form, so the old 80% for complex numbers was really 20%.
- It counts decimals as failures where an exact answer exists, so tier 4's old 82% was really 69%.

## What still fails

None of the 273 test problems fail. These are known limits beyond the suite:

| Limit | Why |
|---|---|
| Matrix and word problems (det, partial fractions, domain, conics, …) can't be built on the watch keypad. Use the Solve screen (dictation or Scribble) or the iPhone app. | The keypad has no brackets or word keys. The keypad does reach complex arithmetic and ÷ long division. |
| Eigenvalues, rank and row-echelon form aren't supported; matrix powers stop at 10. | Not in scope. Powers are capped to keep the watch's 32-bit math safe. |
| Partial fractions need the bottom to split into linear and x² factors (or ax⁴ + bx² + c). | Irreducible cubics need exact roots the solver can't write. |
| Complex roots of complex numbers, and polar form, aren't supported. | Not in scope; √ of a negative number works. |
| Sequences must be arithmetic, geometric or quadratic, with at least 3 terms. | Other patterns are ambiguous from a few terms. |
| Conics with an xy term (rotated) aren't supported. | That needs a rotation of axes. |
| Domains involving tan, and ranges of general rational functions like x/(x² + 1), aren't supported. | These need calculus or a discriminant argument the solver doesn't do yet; it says so instead of guessing. |

## Rerunning

Push to any branch and open the `logic.yml` run; the summary shows the table above. To refresh the "before" column, replace `ci/Stress/baseline.json` with a newer `results.json`.
