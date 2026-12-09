# Algebra solver: stress test and expansion report

## How it was tested

- **584 problems** in `ci/Stress/cases.txt`, in nine tiers from easy to hard. Tier 6 covers the new topics, tier 7 covers harder problems in the same topics, tier 8 covers the problem types from a class quiz and an Algebra II worksheet, and tier 9 covers eleven topic groups from pre-algebra to word problems and like radicals.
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
- Tier 9 added these checks:
  - `list`: a set of values, in any order
  - `ode`: the answer y satisfies dy/dx = f(x, y) at random points, and either has a constant C or meets the starting value
  - `dioph`: x and y in terms of k satisfy the equation, and the step in k gives every integer solution
  - forms `interval` (interval notation), `rationalized` (no root left underneath) and `antiderivative` (compares derivatives, so any + C is fine)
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
| 7. Matrices: rank, rref, eigenvalues, eigenvectors, big and negative powers | 14 | 7% | **100%** |
| 7. Complex: polar form, argument, roots, √(a + bi) | 12 | 17% | **100%** |
| 7. Partial fractions with quartic bottoms | 6 | 67% | **100%** |
| 7. Sequences: cubic, Fibonacci-style, Sₙ formula, two given terms, recursive, Σ to ∞ | 13 | 15% | **100%** |
| 7. Conics with an xy term | 8 | 38% | **100%** |
| 7. Functions: tan domains, rational and sin/cos ranges | 15 | 40% | **100%** |
| 8. Quadratic features: quiz wording, maximum height, intercepts, smallest root | 20 | 45% | **100%** |
| 8. nth roots and rounding to the nearest hundredth | 14 | 71% | **100%** |
| 8. Operations on functions: f ± g, fg, f/g, f∘g, 3f(x) − 4g(x) | 13 | 85% | **100%** |
| 8. Inverses and inverse checks | 8 | 63% | **100%** |
| 9. Pre-algebra | 19 | 37% | **100%** |
| 9. More algebra | 21 | 43% | **100%** |
| 9. Functions and graphing | 15 | 0% | **100%** |
| 9. Trigonometry | 23 | 0% | **100%** |
| 9. Precalculus | 17 | 0% | **100%** |
| 9. Calculus | 27 | 7% | **100%** |
| 9. Linear algebra | 12 | 8% | **100%** |
| 9. Discrete math and number theory | 19 | 5% | **100%** |
| 9. Probability and statistics | 14 | 0% | **100%** |
| 9. Word problems | 11 | 0% | **100%** |
| 9. Adding and subtracting like radicals | 10 | 0% | **100%** |
| **Total** | **584** | **45% (260)** | **100% (584)** |

- After the changes there are no crashes or timeouts, and all 584 answers come with worked steps.
- The 1,038 logic tests pass. That includes all 707 from before tier 9, so nothing regressed.
- The like-radicals group was added last. Its "before" is the solver at `6e5a6e5`, read from the code rather than run: it gave every one of these as a decimal and read 2⁴√176 as 2⁴ × √176.
- Tier 7 was added after the first round. Its "before" column is the solver as it was then (`3e35c79`), which passed 18 of 68.
- Tier 8 was added after tier 7. Its "before" column is the solver at `838229a`, which passed 35 of 55.
- Tier 9 was added after tier 8. Its "before" column is the solver at `cb80ffd`, which passed 20 of 178. Each group was added, tested and run against the full suite before the next one started.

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

### Harder problems (tier 7)
These used to fail or weren't supported. Each one shows its working.

| Topic | What it does now | Example |
|---|---|---|
| Rank and rref | Gauss–Jordan elimination, one step per column with the row moves written out ("R2 − 2R1, swap R2 and R3") | rank of [[1, 2, 3], [2, 4, 6], [1, 0, 1]] = 2 |
| Eigenvalues | 2 × 2 to 4 × 4. Builds det(A − λI) = 0, then factors it or uses the quadratic formula. Answers are exact, including radicals and complex pairs, and checked against the trace and determinant. Also gives the characteristic polynomial. | [[2, 1], [1, 3]] gives λ = (5 ± √5)/2 |
| Eigenvectors | Row reduces A − λI, sets the free variable to 1 and scales to whole numbers. 2 × 2 matrices with radical eigenvalues get exact vectors. | [[4, 1], [2, 3]]: λ = 2: [−1, 2]; λ = 5: [1, 1] |
| Matrix powers | Up to A⁶⁴ by repeated squaring (A², A⁴, A⁸, …); negative powers through the inverse; `^(−2)` with brackets | [[1, 1], [0, 1]]²⁰ = [[1, 20], [0, 1]] |
| Polar form and argument | r from √(a² + b²) and θ from the quadrant, with radians and e^(iθ) form in the notes | −2 + 2i√3 = 4(cos 120° + i sin 120°) |
| Complex roots | Square roots solved exactly from p² − q² = a and 2pq = b. Other roots use De Moivre, exact when the angles are multiples of 30° or 45°. | cube roots of 8i: √3 + i, −√3 + i, −2i |
| Partial fractions | Any quartic bottom that splits into two whole-number x² factors | 5/(x⁴ + x³ + 2x² + x + 1) splits over (x² + 1)(x² + x + 1) |
| Sequences | Cubic and higher rules from repeated differences; aₙ = p·aₙ₋₁ + q·aₙ₋₂ patterns (Fibonacci); Sₙ as a formula in n; d or r from two given terms; recursive rules like aₙ = 3aₙ₋₁ + 1; geometric Σ to ∞; "is N a term?" | 2, 10, 30, 68, 130 gives aₙ = n³ + n |
| Conics with an xy term | B² − 4AC names the type. Finds the center and the turning angle, then the axes from the turned equation. Also handles degenerate cases and gives asymptotes. | 5x² + 4xy + 2y² − 24x − 12y + 18 = 0 is an ellipse turned 26.57°, center (2, 1), a = 2√3, b = √2 |
| Domains with tan | tan(u), 1/sin(u) and 1/cos(u) with u = ax + b, in degrees | tan(2x): x ≠ 45° + 90°k |
| Ranges | p(x)/q(x) up to x² over x² by the discriminant in y, including holes; shifted or scaled sin and cos; e^(−x²) now gives 0 < y ≤ 1 instead of e⁰ | (2x² + 3)/(x² + 1): 2 < y ≤ 3 |
| Watch keypad | An equation typed with both x and y now goes to the conic solver | x² + y² = 25 gives a circle with center (0, 0) and radius 5 |

### Quiz and worksheet problems (tier 8)

| Topic | What it does now | Example |
|---|---|---|
| Quiz wording | "What is the range of this quadratic? f(x) = …", "of the following quadratic:" and "name the …" are read as "range of f(x) = …" | the domain of (x − 3)² + 2 is all real numbers |
| Word problems | A question asking for the maximum (or minimum), with the function at the end, finds the maximum | "What is the maximum height that the ball reaches? f(x) = −16x² + 96x + 5" gives 149 at x = 3 |
| Roots and intercepts | Smallest or largest root; x-intercepts as points; the y-intercept of a curve as (0, f(0)); the axis of symmetry from a given vertex | x² − x − 6 crosses the x-axis at (−2, 0) and (3, 0) |
| Rounding | "to the nearest tenth, hundredth, thousandth or whole number" or "to N decimal places" works the value out, then rounds it | ∛548 to the nearest hundredth is 8.18 |
| Formulas | "r = ∛(V/π), find r when V = 500" puts the number in | r ≈ 5.42 |
| Combining functions | k·f(x) ± m·g(x) is multiplied out. "Inverses of each other?" and "show (f∘g)(x) = x" check both compositions. | with f = 2x + 3 and g = 3x − 4, 3f(x) − 4g(x) = −6x + 25 |

### Topic groups (tier 9)
Cases are stress problems checked by SymPy. Logic tests are the new checks in `ci/LogicTests/main.swift` (an answer check and a has-steps check for most problems). Every answer has worked steps.

| Group | Cases | Logic tests | What it does now | Example |
|---|---|---|---|---|
| Pre-algebra | 19 | 26 | Percents (of, what percent, increase, reverse), ratios, scientific notation, GCF, LCM, prime factors, mixed numbers, unit conversions | prime factorization of 360 = 2³ × 3² × 5 |
| More algebra | 21 | 20 | Piecewise functions, factor and remainder theorems, possible rational roots, Descartes' rule of signs, vertex form, rationalizing, direct and inverse variation | rationalize 3/(2 − √3) = 6 + 3√3 |
| Functions and graphing | 15 | 15 | Transformations, asymptotes and holes, end behavior, even/odd, one-to-one. "graph y = …" draws the curve on the answer card with roots and intercepts marked | holes of (x² − 4)/(x − 2): (2, 4) |
| Trigonometry | 23 | 38 | Exact values in degrees and radians, sec/csc/cot, inverse trig, identities, equations on an interval and in general, laws of sines and cosines, polar points, De Moivre | in triangle ABC, a = 5, b = 7, C = 60°: c = √39 |
| Precalculus | 17 | 34 | Vectors (dot, cross, size, angle, unit), eliminating the parameter, binomial theorem and single terms, proof by induction (or "False" with a counterexample), limits (substitution, cancelling, conjugates, ∞, sin(x)/x) | lim x→0 (√(x + 4) − 2)/x = 1/4 |
| Calculus | 27 | 33 | Product, quotient and chain rules; implicit dy/dx; integrals by table, substitution, parts and partial fractions; definite integrals; area between curves; optimization; related rates; Maclaurin and Taylor series; first-order differential equations with or without a starting value | ∫ (3x + 5)/(x² + 3x + 2) dx = 2ln\|x + 1\| + ln\|x + 2\| + C |
| Linear algebra | 12 | 26 | Gaussian elimination on the augmented matrix, Cramer's rule (falls back to row reduction when D = 0), span, independence (with the dependency), spanning Rⁿ, bases for the column, row and null space | null space of [[1, 2], [2, 4]]: basis {(−2, 1)} |
| Discrete math | 19 | 46 | a mod m, powers mod m by repeated squaring, inverses by Euclid, linear congruences and the Chinese remainder theorem, Diophantine equations, P(n, r), C(n, r), letter arrangements, committees, recurrence closed forms, truth tables, Boolean simplification | x ≡ 2 (mod 3), x ≡ 3 (mod 5): x ≡ 8 (mod 15) |
| Statistics | 14 | 30 | Mean, median, mode, range, variance and standard deviation (population and sample), least-squares line with r, binomial and normal probabilities, z-scores, drawing with or without replacement, addition, multiplication and conditional rules | sample standard deviation of 1, 2, 3, 4, 5 = √10/2 |
| Word problems | 11 | 24 | Mixture, work, two travellers, d = rt, simple, compound and continuous interest, ages, consecutive integers, number sentences, rectangle perimeter. Each is written as an equation, then solved with the usual steps | 20% and 50% solutions to make 30%: x = 20 liters |
| Like radicals | 10 | 37 | Adds and subtracts roots: simplifies each root, then adds the numbers in front of roots with the same index and the same number inside. A whole number before ⁴√ or a higher index is the number in front (2⁴√176 is 2 × ∜176) | ∛6 + ∛48 = ∛6 + 2∛6 = 3∛6 |

Smaller display changes: a function after a letter gets a space (x sin(x), not xsin(x)), and ln|x + 1| has no extra brackets.

### Checker fixes (not counted as solver changes)
- Tier 9: the list check compares Python integers correctly, antiderivatives with ln|u| are compared as ln(u) (SymPy can't differentiate |u| for complex u), and "$300" is read as 300.
- The checker now reads "2log(x)" as base 10.
- It skips points like (±√5, 0) instead of erroring.
- It reads the radius from the answer only.
- It requires a + bi form, so the old 80% for complex numbers was really 20%.
- It counts decimals as failures where an exact answer exists, so tier 4's old 82% was really 69%.
- It reads "Maximum value 149 at x = 3" as 149, and four tier-8 patterns now accept the |x| form in the notes and "isn't a function". Tier 8's old 29 of 55 was really 35.

## What still fails

None of the 584 test problems fail. These are known limits beyond the suite:

| Limit | Why |
|---|---|
| Matrix and word problems (det, eigenvalues, partial fractions, domain, …) can't be built on the watch keypad. Use the Solve screen (dictation or Scribble) or the iPhone app. | The keypad has no brackets or word keys. It does reach complex arithmetic, ÷ long division and conics typed as equations. |
| Eigenvalues stop at 4 × 4. Cubic and quartic roots that aren't fractions come out as decimals. Complex eigenvalues get no eigenvectors. | Exact cubic roots (Cardano) are too long to read on a watch. |
| Matrix powers stop at 64. | This keeps the watch's 32-bit math from overflowing. |
| Partial fractions need the bottom to split into whole-number linear and x² factors. | Irreducible cubics need exact roots the solver can't write. |
| Complex roots are exact only when the angle is a multiple of 30° or 45° and the size has an exact root. Otherwise they are decimals. | Other angles have no short exact cos and sin. |
| "solve z³ = −8" gives only the real root z = −2. "cube roots of −8" gives all three. | An equation is solved over the real numbers unless it has i in it. |
| Sequences need at least 5 terms for cubic or two-term-recurrence patterns, and 3 for the others. Recurrences found from a list are written with the two terms before, so 1, 3, 7, 15, 31 (aₙ = 2aₙ₋₁ + 1) shows as aₙ = 3aₙ₋₁ − 2aₙ₋₂. Give the rule itself to get the shorter form. | Fewer terms fit many different patterns. |
| Infinite sums must be geometric. | Other series need convergence tests. |
| Turned parabolas give the vertex, the axis and the direction, but not the focus or directrix. Angles that aren't whole degrees are rounded to 2 places. | Not in scope yet. |
| √(x²) gives x and ⁴√(16x⁸y⁴) gives 2x²y. The \|x\| forms are in the notes. | That is how the class writes them: letters stand for numbers ≥ 0. |
| Rounding works on a single value. An equation with "to the nearest hundredth" keeps its exact answer, with decimals in the notes. | Kept short on purpose. |
| Smallest or largest root and x-intercepts need a polynomial in one letter. | Other equations go to the general solver, which doesn't sort roots. |
| Domains with tan, 1/sin or 1/cos need a linear inside and no other restrictions in the same function. Ranges need calculus beyond x² over x² (e.g. x³/(x² + 1), x·eˣ). | The solver says it can't do these instead of guessing. |
| Integration by parts handles a polynomial times eᵃˣ⁺ᵇ, sin or cos. Partial-fraction integrals need distinct rational roots. No trig substitution. | These cover the textbook cases; others say "can't do yet" instead of guessing. |
| Differential equations: dy/dx = f(x), y′ = p(x)y, and y′ + py = polynomial with p a constant. | Other first-order and second-order equations need methods the solver doesn't have. |
| Cramer's rule goes up to 3 letters and Gaussian elimination up to 4. Vectors must be numbers. | Bigger systems don't fit the watch screen. |
| Recurrence closed forms need order 1 or 2 with fraction roots. Fibonacci-style rules (irrational roots) aren't written in closed form. | Those need surds in powers. |
| Boolean simplification goes up to 4 letters. Number theory works in the watch's 32-bit whole numbers: answers that don't fit say "too big" instead of crashing. | Bigger cases need more than a brute-force search or bigger numbers. |
| Normal-distribution answers are 4-place decimals. | There is no exact form. |
| Word problems follow the patterns listed above. Age problems give the child's age. Rectangles need the perimeter, not the area. Other wordings get "I don't know" instead of a guess. | Free-form word problems need a language model, which the watch doesn't have. |
| The graph on the answer card was checked in tests, not on a watch. | It needs a build on a device. |

## Rerunning

Push to any branch and open the `logic.yml` run; the summary shows the table above. To refresh the "before" column, replace `ci/Stress/baseline.json` with a newer `results.json`.
