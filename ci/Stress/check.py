"""Runs SmartCalc's solver on every case in cases.txt and checks each answer against SymPy.

Usage: python3 check.py <stress binary> <cases.txt> <output folder> [baseline results.json]

Writes results.json (every case with its outcome) and report.md (pass rate per tier and every failure).
A failure is one of: crash, timeout, unsupported (the solver said it can't do it), wrong, inexact
(a decimal where an exact answer exists).
"""
import cmath
import json
import math
import random
import re
import subprocess
import sys
import time
from collections import OrderedDict

from sympy import (Abs, And, E, Eq, FiniteSet, I, Interval, Matrix, Mul, Pow, Rational, S, Symbol, Union, apart,
                   cbrt, conjugate, exp, factor_list, log, oo, pi, real_root, root,
                   solve, solveset, sqrt, summation, sympify, Add, Complement, Intersection, EmptySet, nsimplify,
                   sin, cos, tan, asin, acos, atan, sec, csc, cot, diff, integrate, limit, series, binomial, factorial,
                   gcd, lcm, expand, simplify)
from sympy.calculus.util import continuous_domain, function_range
from sympy.sets.conditionset import ConditionSet
from sympy.parsing.sympy_parser import (convert_xor, implicit_multiplication_application, parse_expr,
                                        standard_transformations)

TIMEOUT = 10
SYMBOLS = {name: Symbol(name) for name in "abcdghklmnprstvwxyz"}
x, y = SYMBOLS["x"], SYMBOLS["y"]
def unevaluated_eq(left, right):
    return Eq(left, right, evaluate=False)


REF_NAMESPACE = dict(SYMBOLS, Eq=unevaluated_eq, Rational=Rational, sqrt=sqrt, cbrt=cbrt, Abs=Abs, exp=exp, log=log, pi=pi, I=I,
                     And=And, Matrix=Matrix, conjugate=conjugate, summation=summation, oo=oo, S=S,
                     continuous_domain=continuous_domain, function_range=function_range, Interval=Interval,
                     Union=Union, E=E, FiniteSet=FiniteSet, Complement=Complement, sin=sin, cos=cos, tan=tan,
                     asin=asin, acos=acos, atan=atan, sec=sec, csc=csc, cot=cot, diff=diff, integrate=integrate,
                     limit=limit, series=series, binomial=binomial, factorial=factorial, gcd=gcd, lcm=lcm)
TRANSFORMS = standard_transformations + (implicit_multiplication_application, convert_xor)
SUPERSCRIPTS = str.maketrans("⁰¹²³⁴⁵⁶⁷⁸⁹⁻⁺ⁿ", "0123456789-+n")
SUBSCRIPTS = str.maketrans("₀₁₂₃₄₅₆₇₈₉", "0123456789")
SEVERITY = ["crash", "timeout", "wrong", "unsupported", "inexact"]


class Unreadable(Exception):
    pass


# MARK: Reading SmartCalc's answers

def logb(base, value):
    return log(value, base)


def log10(value):
    return log(value, 10)


def sympy_text(s):
    """SmartCalc's math text → text SymPy can parse: 2√3 → 2sqrt(3), x² → x**(2), log₂(x) → logb(2,x)."""
    s = (s.replace("−", "-").replace("–", "-").replace("×", "*").replace("·", "*").replace("÷", "/")
         .replace("π", " pi ").replace("∞", "oo").replace("√_⟦", "√"))
    s = re.sub(r"\|([^|]+)\|", r"(Abs(\1))", s)  # ln|x − 1| → ln(Abs(x − 1))
    out = ""
    i = 0
    while i < len(s):
        index = re.match(r"([⁰¹²³⁴⁵⁶⁷⁸⁹]+)√", s[i:])
        if index or s[i] in "√∛∜":
            if index:
                n = int(index.group(1).translate(SUPERSCRIPTS))
                i += len(index.group(0))
            else:
                n = {"√": 2, "∛": 3, "∜": 4}[s[i]]
                i += 1
            if i < len(s) and s[i] == "(":
                depth, j = 0, i
                while j < len(s):
                    depth += {"(": 1, ")": -1}.get(s[j], 0)
                    if depth == 0:
                        break
                    j += 1
                operand, i = s[i + 1:j], j + 1
            else:
                operand = re.match(r"[0-9.]*[a-zA-Z]*", s[i:]).group(0)
                i += len(operand)
            if not operand:
                raise Unreadable("empty root")
            inner = sympy_text(operand)
            out += f" sqrt({inner})" if n == 2 else (f" real_root({inner},{n})" if n % 2 else f" root({inner},{n})")
            continue
        out += s[i]
        i += 1
    s = re.sub(r"[⁰¹²³⁴⁵⁶⁷⁸⁹⁻⁺ⁿ]+", lambda m: "**(" + m.group(0).translate(SUPERSCRIPTS) + ")", out)
    s = re.sub(r"log([₀₁₂₃₄₅₆₇₈₉]+)\s*\(", lambda m: "LOGB(" + m.group(1).translate(SUBSCRIPTS) + ",", s)
    s = re.sub(r"log_(\d+)\s*\(", r"LOGB(\1,", s)
    s = re.sub(r"(?<![A-Za-z])ln\s*\(", "LN(", s)
    s = re.sub(r"(?<![A-Za-z])ln\s+([0-9a-z]+)", r"LN(\1)", s)
    s = re.sub(r"(?<![A-Za-z])log\s*\(", "log10(", s)
    s = re.sub(r"(?<![A-Za-z])log\s+([0-9a-z]+)", r"log10(\1)", s)
    return s.replace("LOGB(", " logb(").replace("LN(", " log(").replace("log10(", " log10(")


def read_math(text, complex_unit=False):
    s = sympy_text(re.sub(r"(?<=[A-Za-z0-9)])√", "·√", text.strip()))
    names = {"e": E, "pi": pi, "sqrt": sqrt, "root": root, "real_root": real_root, "logb": logb, "log10": log10,
             "log": log, "oo": oo}
    if complex_unit:
        names["i"] = I
    try:
        return parse_expr(s, local_dict=names, transformations=TRANSFORMS)
    except Exception as error:
        raise Unreadable(f"can't read {text!r} ({s!r}): {error}")


def plus_minus(text):
    """'1 ± √3' → ['1 + √3', '1 - √3']."""
    if "±" not in text:
        return [text]
    return plus_minus(text.replace("±", "+", 1)) + plus_minus(text.replace("±", "-", 1))


def numeric(value):
    v = complex(value.evalf(30))
    return v


def close(a, b):
    return abs(a - b) <= 1e-6 * max(1.0, abs(a), abs(b))


def same_numbers(left, right):
    left, right = sorted(left, key=lambda v: (v.real, v.imag)), sorted(right, key=lambda v: (v.real, v.imag))
    def unique(values):
        kept = []
        for v in values:
            if not any(close(v, k) for k in kept):
                kept.append(v)
        return kept
    left, right = unique(left), unique(right)
    return len(left) == len(right) and all(close(a, b) for a, b in zip(left, right))


def has_decimal(text):
    return re.search(r"\d\.\d", text) is not None


def strip_label(answer):
    """'det = −2' → '−2', 'f⁻¹(x) = (3x + 1)/(2 − x)' → '(3x + 1)/(2 − x)', 'Maximum value 149 at x = 3' → '149'."""
    m = re.match(r"^(?:local\s+)?(?:maximum|minimum)\s+(?:value\s+)?(.+?)\s+at\b", answer, re.I)
    if m:
        return m.group(1)
    return answer.split(" = ")[-1] if " = " in answer else answer


def without_units(text):
    """'20 liters' → '20', '72π cm³/s' → '72π', '15%' → '15', '45°' → '45'."""
    text = re.sub(r"^\$\s*", "", re.sub(r"\s*[%°]\s*$", "", text.strip()))
    return re.sub(r"(?<=[\dπ)])\s+[A-Za-z$][A-Za-z²³/. ]*$", "", text)


def listed_values(answer):
    """'x = π/6 or x = 5π/6', '±1, ±2, ±1/2', 'x = 60° or x = 240°' → the values."""
    values = []
    for piece in re.split(r"\s+or\s+|,\s*", answer.strip()):
        piece = re.sub(r"^\s*[a-zθ]\s*=\s*", "", piece).replace("°", "").strip()
        if piece:
            values += [read_math(t) for t in plus_minus(piece)]
    return values


def solution_values(answer, var_names):
    """'x = 2 or x = −3' → ('set', [2, −3]); 'No solution' → ('empty', []); 'Every number works' → ('all', [])."""
    a = re.sub(r"\s*\((?:double|twice|repeated)[^)]*\)", "", answer.strip())
    low = a.lower()
    if re.match(r"^no (real )?solutions?\b", low):
        return "empty", []
    if "every number" in low or "all real" in low:
        excluded = re.search(r"except (.+)$", a)
        if excluded:
            values = []
            for piece in re.split(r"\s+and\s+|,\s*", excluded.group(1)):
                m = re.match(r"^\s*[a-z]\s*=\s*(.+)$", piece)
                if not m:
                    raise Unreadable(piece)
                values += [read_math(t) for t in plus_minus(m.group(1))]
            return "allbut", values
        return "all", []
    values = []
    for piece in re.split(r"\s+or\s+|,\s*(?=[a-z]\s*[=≈])", a):
        m = re.match(r"^\s*([a-z])\s*[=≈]\s*(.+)$", piece)
        if not m or (var_names and m.group(1) not in var_names):
            raise Unreadable(piece)
        values += [read_math(t) for t in plus_minus(m.group(2))]
    return "set", values


def checked_candidates(eq, var):
    """When solveset gives up (log equations), solve() and keep the answers that really work."""
    kept = []
    for c in solve(eq, var):
        v = numeric(c)
        if abs(v.imag) > 1e-9:
            continue
        try:
            left, right = numeric(eq.lhs.subs(var, c)), numeric(eq.rhs.subs(var, c))
        except (TypeError, ValueError, ZeroDivisionError):
            continue
        if abs(left.imag) < 1e-9 and abs(right.imag) < 1e-9 and close(left, right):
            kept.append(c)
    return kept


def reference_solutions(eq, var):
    found = solveset(eq, var, S.Reals)
    if found.has(ConditionSet):
        kept = checked_candidates(eq, var)
        return ("set", kept) if kept else ("empty", [])
    if found == S.Reals:
        return "all", []
    if found is S.EmptySet:
        return "empty", []
    if isinstance(found, FiniteSet):
        return "set", list(found)
    if isinstance(found, Complement) and found.args[0] == S.Reals and isinstance(found.args[1], FiniteSet):
        return "allbut", list(found.args[1])
    raise RuntimeError(f"SymPy gave {found}")


def describe(kind, values):
    if kind in ("empty", "all"):
        return {"empty": "no solution", "all": "every number"}[kind]
    shown = ", ".join(str(v) for v in values)
    return f"every number except {shown}" if kind == "allbut" else "{" + shown + "}"


# MARK: Sets (inequalities, domains and ranges)

def bound(text):
    return read_math(text.replace("∞", "oo"))


def atom_set(piece, v):
    piece = piece.strip()
    ops = {"<": "<", "≤": "<=", ">": ">", "≥": ">="}
    m = re.match(rf"^(.+?)\s*([<≤])\s*{v}\s*([<≤])\s*(.+)$", piece)
    if m:
        lo, hi = bound(m.group(1)), bound(m.group(4))
        return Interval(lo, hi, left_open=m.group(2) == "<", right_open=m.group(3) == "<")
    m = re.match(rf"^{v}\s*([<≤>≥=≠])\s*(.+)$", piece)
    if m:
        op, values = m.group(1), [bound(t) for t in plus_minus(m.group(2))]
        k = values[0]
        if op == "=":
            return FiniteSet(*values)
        if op == "≠":
            return Complement(S.Reals, FiniteSet(*values))
        return {"<": Interval.open(-oo, k), "≤": Interval(-oo, k), ">": Interval.open(k, oo), "≥": Interval(k, oo)}[op]
    m = re.match(rf"^(.+?)\s*([<≤>≥])\s*{v}$", piece)
    if m:
        flipped = {"<": ">", "≤": "≥", ">": "<", "≥": "≤"}[m.group(2)]
        return atom_set(f"{v} {flipped} {m.group(1)}", v)
    m = re.match(r"^([\[(])\s*(.+?)\s*,\s*(.+?)\s*([\])])$", piece)
    if m:
        return Interval(bound(m.group(2)), bound(m.group(3)), left_open=m.group(1) == "(", right_open=m.group(4) == ")")
    raise Unreadable(piece)


def answer_set(answer, v):
    a = answer.strip()
    a = re.sub(r"^(?:domain|range)\s*:\s*", "", a, flags=re.I)
    low = a.lower()
    if re.match(r"^no (real )?solutions?\b", low):
        return S.EmptySet
    if "every number" in low or "all real" in low:
        result = S.Reals
        excluded = re.search(r"except (.+)$", a)
        if excluded:
            values = []
            for piece in re.split(r"\s+and\s+|,\s*", excluded.group(1)):
                m = re.match(rf"^\s*(?:{v}\s*=\s*)?(.+)$", piece)
                values += [bound(t) for t in plus_minus(m.group(1))]
            result = Complement(S.Reals, FiniteSet(*values))
        return result
    result = S.EmptySet
    for part in re.split(r"\s+or\s+|\s*∪\s*", a):
        piece_set = S.Reals
        for atom in re.split(r"\s+and\s+|,\s+(?=[a-z]\s*[≠<>≤≥])", part):
            piece_set = Intersection(piece_set, atom_set(atom, v))
        result = Union(result, piece_set)
    return result


def membership(s, t):
    c = s.contains(t)
    if c in (True, False):
        return bool(c)
    raise RuntimeError(f"can't tell if {t} is in {s}")


def same_set(a, b):
    points = set()
    for s in (a, b):
        for p in s.boundary if s.boundary.is_FiniteSet else []:
            if p.is_finite:
                points.add(float(p))
    tests = {0.0, 0.37, -0.37, 1000.0, -1000.0}
    ordered = sorted(points)
    for p in ordered:
        tests |= {p, p - 1e-4, p + 1e-4}
    for lo, hi in zip(ordered, ordered[1:]):
        tests.add((lo + hi) / 2)
    if ordered:
        tests |= {ordered[0] - 1, ordered[-1] + 1}
    for t in tests:
        r = nsimplify(t, rational=True)
        if membership(a, r) != membership(b, r):
            return False
    return True


# MARK: Expressions

def random_points(symbols, count=6, positive=False):
    rng = random.Random(7)
    for _ in range(count):
        yield {s: Rational(rng.randint(55, 290), 100) if positive else Rational(rng.choice([-1, 1]) * rng.randint(55, 290), 100)
               for s in symbols}


def equivalent(a, b, positive=False):
    symbols = sorted(a.free_symbols | b.free_symbols, key=str)
    tested = 0
    for point in random_points(symbols, positive=positive):
        try:
            va, vb = numeric(a.subs(point)), numeric(b.subs(point))
        except (TypeError, ValueError, ZeroDivisionError):
            continue
        if any(v != v or abs(v) == float("inf") for v in (va, vb)):
            continue
        tested += 1
        if not close(va, vb):
            return False
    return tested >= 2


def factor_count(e):
    """Factors with x in them, with repeats: 2(x − 2)(x + 2)² has 3."""
    count = 0
    for f in Mul.make_args(e):
        base, power = (f.args if isinstance(f, Pow) else (f, 1))
        if base.free_symbols:
            count += int(power) if getattr(power, "is_Integer", False) and power > 0 else 1
    return count


def form_problem(form, answer_expr, reference):
    """Nil when the answer is written the way the question asked, otherwise what's wrong."""
    if form == "factored":
        expected = sum(m for f, m in factor_list(reference)[1])
        if factor_count(answer_expr) != expected:
            return f"not fully factored (expected {expected} factors)"
    elif form == "apart":
        terms = Add.make_args(answer_expr)
        if len(terms) < 2:
            return "not split into partial fractions"
        for t in terms:
            _, den = t.as_numer_denom()
            if den.free_symbols and len([f for f, _ in factor_list(den)[1]]) > 1:
                return f"term {t} still has a product underneath"
    elif form == "divided":
        for t in Add.make_args(answer_expr):
            num, den = t.as_numer_denom()
            if den.free_symbols and num.free_symbols and num.as_poly(x) and den.as_poly(x) \
                    and num.as_poly(x).degree() >= den.as_poly(x).degree():
                return "the leftover fraction isn't proper"
    elif form == "logexpanded":
        for atom in answer_expr.atoms(log):
            if not (atom.args[0].is_Symbol or atom.args[0].is_Number):
                return f"log({atom.args[0]}) isn't expanded"
    elif form == "logcondensed":
        if len([a for a in answer_expr.atoms(log) if a.free_symbols]) != 1:
            return "not a single log"
    return None


# MARK: Conics

def conic_facts(eq):
    p = (eq.lhs - eq.rhs).expand()
    B = p.coeff(x, 1).coeff(y, 1)
    if B != 0:
        A, C = p.coeff(x, 2), p.coeff(y, 2)
        D, E2 = p.coeff(x, 1).subs(y, 0), p.coeff(y, 1).subs(x, 0)
        disc = B ** 2 - 4 * A * C
        if disc == 0:
            return {"type": "parabola", "point": None}
        center = solve([2 * A * x + B * y + D, B * x + 2 * C * y + E2], [x, y])
        return {"type": "ellipse" if disc < 0 else "hyperbola", "point": (center[x], center[y])}
    A, C = p.coeff(x, 2), p.coeff(y, 2)
    D, E2 = p.coeff(x, 1).subs(y, 0), p.coeff(y, 1).subs(x, 0)
    F = p.subs({x: 0, y: 0})
    if A == 0 or C == 0:
        if C == 0:
            h = -D / (2 * A)
            k = solve(p.subs(x, h), y)[0]
        else:
            k = -E2 / (2 * C)
            h = solve(p.subs(y, k), x)[0]
        return {"type": "parabola", "point": (h, k)}
    h, k = -D / (2 * A), -E2 / (2 * C)
    if A == C:
        r = sqrt((A * h ** 2 + C * k ** 2 - F) / A)
        return {"type": "circle", "point": (h, k), "radius": r}
    return {"type": "ellipse" if A * C > 0 else "hyperbola", "point": (h, k)}


def check_conic(result, eq):
    facts = conic_facts(eq)
    text = " ".join([result.get("answer", "")] + result.get("notes", []))
    if facts["type"] not in text.lower():
        return "wrong", f"expected a {facts['type']}"
    points = []
    for m in re.finditer(r"\(\s*([^(),]+?)\s*,\s*([^(),]+?)\s*\)", text):
        try:
            points.append((numeric(read_math(m.group(1))), numeric(read_math(m.group(2)))))
        except Exception:
            pass  # points like (±√5, 0) aren't single points
    h, k = (numeric(facts["point"][0]), numeric(facts["point"][1])) if facts["point"] else (None, None)
    if facts["point"] and not any(close(a, h) and close(b, k) for a, b in points):
        return "wrong", f"expected the point ({facts['point'][0]}, {facts['point'][1]})"
    if "radius" in facts:
        m = re.search(r"radius\s*(?:=|:|is)?\s*([^,;]+)", result.get("answer", ""))
        if not m or not close(numeric(read_math(m.group(1))), numeric(facts["radius"])):
            return "wrong", f"expected radius {facts['radius']}"
    return "pass", ""


# MARK: Eigenvalues, polar form and complex roots

def answer_values(answer):
    """'λ = 2 or λ = 5', 'z = ±(2 + 3i)' → the values, with i as the imaginary unit."""
    values = []
    for piece in re.split(r"\s+or\s+", answer.strip()):
        piece = piece.split("=", 1)[1] if "=" in piece else piece
        values += [read_math(t, complex_unit=True) for t in plus_minus(piece.strip())]
    return values


def check_eigenvectors(answer, matrix):
    found = []
    for piece in re.split(r";\s*", answer.strip()):
        m = re.match(r"^\s*λ\s*=\s*(.+?)\s*:\s*(.+)$", piece)
        if not m:
            raise Unreadable(piece)
        lam = read_math(m.group(1), complex_unit=True)
        vectors = [Matrix([read_math(t, complex_unit=True) for t in v.split(",")])
                   for v in re.findall(r"\[([^\[\]]+)\]", m.group(2))]
        found.append((lam, vectors))
    expected = matrix.eigenvects()
    if not same_numbers([numeric(l) for l, _ in found], [numeric(v) for v, _, _ in expected]):
        return "wrong", "eigenvalues"
    for lam, vectors in found:
        basis = next(b for v, _, b in expected if close(numeric(v), numeric(lam)))
        if len(vectors) != len(basis):
            return "wrong", f"expected {len(basis)} eigenvector(s) for λ = {lam}"
        for vec in vectors:
            if vec.shape != (matrix.shape[0], 1) or vec.is_zero_matrix:
                return "wrong", f"{list(vec)} can't be an eigenvector"
            if not all(abs(numeric(e)) < 1e-9 for e in (matrix * vec - lam * vec)):
                return "wrong", f"{list(vec)} isn't an eigenvector for λ = {lam}"
    return "pass", ""


def check_polar(answer, z):
    """'√2(cos 45° + i sin 45°)', or just 'θ = 135°' for an argument."""
    want_r, want_t = abs(z), math.degrees(cmath.phase(z))
    nice = abs(want_t / 15 - round(want_t / 15)) < 1e-9
    m = re.search(r"cos\s*\(?\s*([−-]?\d+(?:\.\d+)?)\s*°", answer)
    r_text = None
    if m:
        theta_text = m.group(1)
        head = answer[:answer.find("cos")].strip()
        head = head[:-1].strip() if head.endswith("(") else head
        r_text = head or "1"
    else:
        m = re.search(r"θ\s*[=≈]\s*([−-]?\d+(?:\.\d+)?)\s*°", answer)
        if not m:
            raise Unreadable(answer)
        theta_text = m.group(1)
    theta = float(theta_text.replace("−", "-"))
    off = (theta - want_t) % 360
    if min(off, 360 - off) > (1e-6 if nice else 0.01):
        return "wrong", f"the angle should be {want_t:.4f}°"
    if r_text is not None and not close(abs(numeric(read_math(r_text))), want_r):
        return "wrong", f"r should be {want_r}"
    if nice and "." in theta_text or (r_text and has_decimal(r_text)):
        return "inexact", ""
    return "pass", ""


# MARK: Checking one case

def grade(case, result):
    kind, ref_text = case["kind"], case["reference"]
    if "error" in result:
        if kind == "text" and re.search(ref_text, result["error"], re.I):
            return "pass", ""
        return "unsupported", result["error"]
    answer = result["answer"]
    notes = result.get("notes", [])
    asked_decimals = has_decimal(case["input"])
    form = None
    var = None
    extra = None
    if " | " in ref_text:
        ref_text, extra = [t.strip() for t in ref_text.rsplit(" | ", 1)]
        form = var = extra
    reference = eval(ref_text, {"__builtins__": {}}, REF_NAMESPACE) if kind != "text" else None
    if isinstance(reference, (int, float)):
        reference = sympify(reference)
    case["expected"] = str(reference) if reference is not None else ref_text

    if kind in ("eq", "eqc"):
        v = sorted(reference.free_symbols, key=str)[0]
        ref_kind, ref_values = reference_solutions(reference, v)
        case["expected"] = describe(ref_kind, ref_values)
        got_kind, got_values = solution_values(answer, [str(v)])
        if ref_kind == "allbut" and got_kind == "set" and not got_values:
            return "wrong", ""
        if got_kind != ref_kind:
            return "wrong", ""
        if not same_numbers([numeric(t) for t in got_values], [numeric(t) for t in ref_values]):
            return "wrong", ""
        if kind == "eqc":
            complex_roots = [r for r in solveset(reference, v, S.Complexes) if not r.is_real]
            case["expected"] += "; complex " + ", ".join(str(r) for r in complex_roots)
            note = next((n for n in notes if n.lower().startswith("complex answers")), None)
            if note is None:
                return "wrong", "no complex answers given"
            got = [numeric(read_math(t, complex_unit=True)) for t in
                   sum((plus_minus(p.split("=", 1)[1]) for p in re.split(r"\s+or\s+", note.split(":", 1)[1])), [])]
            if not same_numbers(got, [numeric(r) for r in complex_roots]):
                return "wrong", f"complex answers {note}"
        if (has_decimal(answer) or "≈" in answer) and not asked_decimals:
            exact_exists = all(not r.has(I) and not r.has(real_root) and "CRootOf" not in str(r) and
                               not re.search(r"\*\*\(?1/3", str(r)) for r in ref_values)
            if exact_exists:
                return "inexact", ""
        return "pass", ""

    if kind == "ineq":
        if reference in (S.true, S.false):
            # SymPy settles |x + 1| > −2 straight away.
            expected = S.Reals if reference == S.true else S.EmptySet
            case["expected"] = str(expected)
            return ("pass", "") if same_set(answer_set(answer, "x"), expected) else ("wrong", "")
        v = sorted(reference.free_symbols, key=str)[0]
        parts = reference.args if isinstance(reference, And) else [reference]
        expected = S.Reals
        for part in parts:
            expected = Intersection(expected, solveset(part, v, S.Reals))
        case["expected"] = str(expected)
        if not same_set(answer_set(answer, str(v)), expected):
            return "wrong", ""
        if form == "interval" and not re.search(r"[\[(]\s*[^,\[\]()]+,\s*[^,\[\]()]+[\])]|∅", answer + " " + " ".join(notes)):
            return "wrong", "no interval notation"
        return "pass", ""

    if kind == "set":
        case["expected"] = str(reference)
        return ("pass", "") if same_set(answer_set(answer, var), reference) else ("wrong", "")

    if kind == "sys":
        variables = sorted(set().union(*[e.free_symbols for e in reference]), key=str)
        found = solve(reference, variables, dict=True)
        real = [s for s in found if all(abs(numeric(v).imag) < 1e-9 for v in s.values() if not v.free_symbols)]
        infinite = any(len(s) < len(variables) or any(v.free_symbols for v in s.values()) for s in real)
        low = answer.lower()
        if infinite:
            case["expected"] = "infinitely many solutions"
            return ("pass", "") if "infinitely many" in low else ("wrong", "")
        if not real:
            case["expected"] = "no solution"
            return ("pass", "") if re.match(r"^no (real )?solution", low) else ("wrong", "")
        case["expected"] = "; ".join(", ".join(f"{k} = {s[k]}" for k in variables) for s in real)
        got = []
        for piece in re.split(r"\s+or\s+|;\s*", answer):
            values = dict(re.findall(r"([a-z])\s*=\s*([^,]+)", piece))
            if not values:
                pts = re.findall(r"\(\s*([^(),]+?)\s*,\s*([^(),]+?)\s*\)", piece)
                for px, py in pts:
                    got.append((numeric(read_math(px)), numeric(read_math(py))))
                continue
            if set(values) != {str(v) for v in variables}:
                raise Unreadable(piece)
            got.append(tuple(numeric(read_math(values[str(v)])) for v in variables))
        want = [tuple(numeric(s[v]) for v in variables) for s in real]
        ok = len(got) == len(want) and all(any(all(close(a, b) for a, b in zip(g, w)) for g in got) for w in want)
        return ("pass", "") if ok else ("wrong", "")

    if kind == "param":
        target = SYMBOLS[var]
        expected = solve(reference, target)
        case["expected"] = f"{var} = " + " or ".join(str(e) for e in expected)
        got_kind, got_values = solution_values(answer, [var])
        if got_kind != "set":
            return "wrong", ""
        symbols = sorted(set().union(*[e.free_symbols for e in expected + got_values]), key=str)
        for point in random_points(symbols, count=4, positive=True):
            try:
                g = [numeric(e.subs(point)) for e in got_values]
                w = [numeric(e.subs(point)) for e in expected]
            except (TypeError, ValueError, ZeroDivisionError):
                continue
            if not same_numbers(g, w):
                return "wrong", ""
        return "pass", ""

    if kind == "val":
        if form == "complexform":
            # Simplest form a + bi: no i², no i underneath.
            plain = read_math(strip_label(answer))
            i_symbol = Symbol("i")
            num, den = plain.as_numer_denom()
            if i_symbol in den.free_symbols or (plain.as_poly(i_symbol) is not None and plain.as_poly(i_symbol).degree() > 1)                     or plain.as_poly(i_symbol) is None and i_symbol in plain.free_symbols:
                return "wrong", "not in the form a + bi"
        if form == "rationalized" and re.search(r"/\s*\(?[^()]*√", strip_label(answer)):
            return "wrong", "a root is still underneath"
        got = read_math(without_units(strip_label(answer)), complex_unit=True)
        if not close(numeric(got), numeric(reference)):
            return "wrong", ""
        if has_decimal(answer) and not asked_decimals and nsimplify(reference) == reference:
            return "inexact", ""
        return "pass", ""

    if kind == "expr":
        got = read_math(re.sub(r"\s*\+\s*C\s*$", "", strip_label(answer)))
        if form == "antiderivative":
            # Antiderivatives can differ by a constant, so compare their derivatives.
            got = got.replace(Abs, lambda a: a)  # d/dx ln|u| = u′/u = d/dx ln(u); SymPy can't differentiate Abs of a complex symbol
            return ("pass", "") if equivalent(diff(got, x), diff(reference, x)) else ("wrong", "")
        positive = form in ("logexpanded", "logcondensed") or reference.has(log) or reference.has(sqrt)
        if not equivalent(got, reference, positive=positive):
            return "wrong", ""
        problem = form_problem(form, got, reference) if form else None
        return ("wrong", problem) if problem else ("pass", "")

    if kind == "eig":
        case["expected"] = ", ".join(str(v) for v in reference.eigenvals())
        got = [numeric(v) for v in answer_values(answer)]
        if not same_numbers(got, [numeric(v) for v in reference.eigenvals()]):
            return "wrong", ""
        return ("inexact", "") if has_decimal(answer) else ("pass", "")

    if kind == "eigvec":
        case["expected"] = "; ".join(f"λ = {v}: " + ", ".join(str(list(b)) for b in basis)
                                     for v, _, basis in reference.eigenvects())
        return check_eigenvectors(answer, reference)

    if kind == "polar":
        case["expected"] = f"r = {Abs(reference)}, θ = {math.degrees(cmath.phase(complex(reference.evalf()))):.4f}°"
        return check_polar(answer, complex(reference.evalf()))

    if kind == "croots":
        roots = solve(reference, SYMBOLS["z"])
        case["expected"] = ", ".join(str(r) for r in roots)
        got = [numeric(v) for v in answer_values(answer)]
        if not same_numbers(got, [numeric(r) for r in roots]):
            return "wrong", ""
        return ("inexact", "") if has_decimal(answer) and not asked_decimals else ("pass", "")

    if kind == "mat":
        m = re.search(r"\[.*\]", answer)
        if not m:
            raise Unreadable(answer)
        text = sympy_text(m.group(0))
        rows = re.findall(r"\[([^\[\]]*)\]", text)
        got = Matrix([[sympify(t) for t in r.split(",")] for r in rows])
        return ("pass", "") if got.shape == reference.shape and (got - reference).is_zero_matrix else ("wrong", "")

    if kind == "conic":
        return check_conic(result, reference)

    if kind == "text":
        return ("pass", "") if re.search(ref_text, answer + " " + " ".join(notes), re.I) else ("wrong", "")

    if kind == "list":
        expected = list(reference)
        case["expected"] = ", ".join(str(v) for v in expected)
        if not same_numbers([numeric(v) for v in listed_values(answer)], [numeric(sympify(v)) for v in expected]):
            return "wrong", ""
        return "pass", ""

    if kind == "ode":
        # reference: f(x, y) for dy/dx = f, with "| x0, y0" for a starting value.
        got = read_math(strip_label(answer))
        c = Symbol("C")
        rng = random.Random(3)
        for _ in range(4):
            point = {x: Rational(rng.randint(55, 190), 100), c: Rational(rng.randint(-200, 200), 100)}
            slope = numeric(diff(got, x).subs(point))
            want = numeric(reference.subs(y, got).subs(point))
            if not close(slope, want):
                return "wrong", "doesn't satisfy the equation"
        if extra:
            x0, y0 = [read_math(t) for t in extra.split(",")]
            if c in got.free_symbols or not close(numeric(got.subs(x, x0)), numeric(y0)):
                return "wrong", f"should pass through ({x0}, {y0})"
        elif c not in got.free_symbols:
            return "wrong", "no constant C"
        return "pass", ""

    if kind == "dioph":
        k = SYMBOLS["k"]
        values = dict(re.findall(r"([xy])\s*=\s*([^,;]+)", answer))
        if set(values) != {"x", "y"}:
            raise Unreadable(answer)
        gx, gy = read_math(values["x"]), read_math(values["y"])
        if expand(reference.subs({x: gx, y: gy})) != 0:
            return "wrong", "doesn't satisfy the equation"
        a, b = reference.coeff(x), reference.coeff(y)
        if abs(gx.coeff(k)) != abs(b / gcd(a, b)):
            return "wrong", "not every solution"
        return "pass", ""

    raise RuntimeError(f"unknown kind {kind}")


# MARK: Running

def read_cases(path):
    cases = []
    for number, line in enumerate(open(path, encoding="utf-8"), 1):
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        tier, kind, text, reference = [p.strip() for p in line.split(";;")]
        cases.append({"line": number, "tier": tier, "kind": kind, "input": text, "reference": reference})
    return cases


def run(binary, problem):
    started = time.time()
    try:
        done = subprocess.run([binary, problem], capture_output=True, text=True, timeout=TIMEOUT)
    except subprocess.TimeoutExpired:
        return {"status": "timeout", "seconds": TIMEOUT}
    if done.returncode != 0:
        tail = (done.stderr or done.stdout).strip().splitlines()[-3:]
        return {"status": "crash", "detail": f"exit {done.returncode}: " + " / ".join(tail)}
    result = json.loads(done.stdout.strip().splitlines()[-1])
    result["seconds"] = round(time.time() - started, 3)
    return result


def tier_name(tier):
    names = {"1": "Tier 1: linear", "2": "Tier 2: quadratics", "3": "Tier 3: polynomials and rational",
             "4": "Tier 4: radical, |x|, exp and log", "5": "Tier 5: systems, inequalities, letters"}
    return names.get(tier, "Tier " + tier.replace(" ", ": ", 1))


def grade_case(case, result):
    """Sets the case's outcome and detail from SmartCalc's result."""
    if result.get("status") in ("timeout", "crash"):
        case["outcome"], case["detail"] = result["status"], result.get("detail", "")
    else:
        try:
            case["outcome"], case["detail"] = grade(case, result)
        except Unreadable as error:
            case["outcome"], case["detail"] = "wrong", f"answer not in a form the checker reads: {error}"
        except Exception as error:
            case["outcome"], case["detail"] = "checker-error", f"{type(error).__name__}: {error}"
    case.setdefault("expected", case["reference"])


def main():
    binary, cases_path, out = sys.argv[1], sys.argv[2], sys.argv[3]
    baseline = json.load(open(sys.argv[4], encoding="utf-8")) if len(sys.argv) > 4 else None
    cases = read_cases(cases_path)
    for case in cases:
        result = run(binary, case["input"])
        case["result"] = result
        grade_case(case, result)
        mark = "ok  " if case["outcome"] == "pass" else case["outcome"].upper()
        print(f"{mark:12} {case['input']}  →  {result.get('answer', result.get('error', ''))}", flush=True)

    json.dump(cases, open(f"{out}/results.json", "w", encoding="utf-8"), ensure_ascii=False, indent=1)
    if baseline:
        # Grade the old solver's saved answers with today's checker and references, so before and after compare fairly.
        current = {(c["tier"], c["input"]): c for c in cases}
        for old in baseline:
            now = current.get((old["tier"], old["input"]))
            if now:
                old["kind"], old["reference"] = now["kind"], now["reference"]
                old.pop("expected", None)
            grade_case(old, old["result"])
        json.dump(baseline, open(f"{out}/baseline-regraded.json", "w", encoding="utf-8"), ensure_ascii=False, indent=1)

    tiers = OrderedDict()
    for case in cases:
        tiers.setdefault(case["tier"], []).append(case)
    before = OrderedDict()
    if baseline:
        for case in baseline:
            before.setdefault(case["tier"], []).append(case)

    lines = ["# SmartCalc solver stress test", ""]
    header = "| Tier | Cases | Passed | Pass rate |" + (" Before |" if baseline else "") + " Crash | Timeout | Wrong | Unsupported | Inexact |"
    lines += [header, "|" + "---|" * (header.count("|") - 1)]
    total = passed_total = 0
    for tier, group in tiers.items():
        passed = sum(c["outcome"] == "pass" for c in group)
        total += len(group)
        passed_total += passed
        counts = [sum(c["outcome"] == k for c in group) for k in SEVERITY]
        row = f"| {tier_name(tier)} | {len(group)} | {passed} | {100 * passed / len(group):.0f}% |"
        if baseline:
            old = before.get(tier, [])
            row += f" {100 * sum(c['outcome'] == 'pass' for c in old) / len(old):.0f}% |" if old else " – |"
        row += "".join(f" {n} |" for n in counts)
        lines.append(row)
    lines += ["", f"**Total: {passed_total} of {total} passed ({100 * passed_total / total:.0f}%).**", ""]
    if baseline:
        old_passed = sum(c["outcome"] == "pass" for c in baseline)
        lines += [f"Before = the unchanged solver's saved answers (baseline.json), graded again with this checker: "
                  f"{old_passed} of {len(baseline)} ({100 * old_passed / len(baseline):.0f}%).", ""]
    checker = [c for c in cases if c["outcome"] == "checker-error"]
    failures = sorted([c for c in cases if c["outcome"] not in ("pass", "checker-error")],
                      key=lambda c: (SEVERITY.index(c["outcome"]), c["line"]))
    lines += ["## Failures, most severe first", ""]
    if failures:
        lines += ["| Type | Tier | Input | Expected | SmartCalc gave | Detail |", "|---|---|---|---|---|---|"]
        for c in failures:
            got = c["result"].get("answer", c["result"].get("error", ""))
            cells = [c["outcome"], c["tier"], c["input"], str(c.get("expected", "")), got, c.get("detail", "")]
            lines.append("| " + " | ".join(str(t).replace("|", "\\|").replace("\n", " ")[:160] for t in cells) + " |")
    else:
        lines.append("None.")
    if checker:
        lines += ["", "## Checker problems (not counted as solver failures)", ""]
        for c in checker:
            lines.append(f"- {c['input']}: {c['detail']}")
    with_steps = sum(1 for c in cases if c["outcome"] == "pass" and c["result"].get("steps"))
    lines += ["", f"{with_steps} of {passed_total} passing answers come with worked steps."]
    open(f"{out}/report.md", "w", encoding="utf-8").write("\n".join(lines) + "\n")
    print("\n".join(lines[:len(tiers) + 6]))


if __name__ == "__main__":
    main()
