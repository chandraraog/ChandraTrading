"""Verify the latest source is a statement-preserving extraction of the baseline.

Run from any directory: python tools/verify_refactor.py
This checks source equivalence, not MT5 execution or broker behavior.
Intentional future strategy changes should replace this frozen check with
scenario tests; do not silently regenerate the baseline to hide differences.
"""
from pathlib import Path
import hashlib
import json
import re

ROOT = Path(__file__).resolve().parents[1]
TOKEN_PATTERN = re.compile(
    r'//[^\n]*|/\*[\s\S]*?\*/|"(?:\\.|[^"\\])*"|'
    r"'(?:\\.|[^'\\])*'|[A-Za-z_][A-Za-z_0-9]*|\d+(?:\.\d+)?|"
    r'==|!=|>=|<=|\+\+|--|&&|\|\||\+=|-=|>>|<<|[^\s]'
)


def tokenize(source):
    return [token for token in TOKEN_PATTERN.findall(source)
            if not token.startswith(('//', '/*'))]


def matching_end(tokens, start, opening, closing):
    depth = 0
    for index in range(start, len(tokens)):
        if tokens[index] == opening:
            depth += 1
        elif tokens[index] == closing:
            depth -= 1
            if depth == 0:
                return index
    raise AssertionError(f'Unmatched {opening} at token {start}')


def main():
    baseline = json.loads((ROOT / 'tools/refactor_baseline.json').read_text())
    tokens = tokenize((ROOT / 'TimeCandle EA.mq5').read_text())
    # The current EA intentionally omits a numbered version property.
    # Restore baseline metadata only for the equivalence comparison.
    assert tokens[:3] == ["#", "property", "strict"]
    assert "version" not in tokens
    tokens[3:3] = ["#", "property", "version", json.dumps(baseline["version"])]
    for name, call in baseline['helpers'].items():
        start = next(i for i in range(len(tokens) - 2)
                     if tokens[i:i + 3] == ['void', name, '('])
        parameters_end = matching_end(tokens, start + 2, '(', ')')
        body_start = parameters_end + 1
        assert tokens[body_start] == '{'
        body_end = matching_end(tokens, body_start, '{', '}')
        body = tokens[body_start + 1:body_end]
        del tokens[start:body_end + 1]
        call_tokens = tokenize(call)
        sites = [i for i in range(len(tokens) - len(call_tokens) + 1)
                 if tokens[i:i + len(call_tokens)] == call_tokens]
        assert len(sites) == 1, f'{name}: expected exactly one extracted call'
        index = sites[0]
        tokens[index:index + len(call_tokens)] = body
    actual = hashlib.sha256('\n'.join(tokens).encode()).hexdigest()
    assert actual == baseline['sha256'], 'Statements differ from the v1.10 baseline'
    print(f'PASS: {len(baseline["helpers"])} extracted helpers; '
          'all original tokens and statement order preserved (except version).')


if __name__ == '__main__':
    main()
