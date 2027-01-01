#!/usr/bin/env python3
"""Make each translated function leave the shared registers as it found them.

With non_volatile_as_local the translation holds r14-r31 and f14-f31 in C++ variables. Before it calls
a function that shares registers (an exception funclet, share_registers, setjmp) it copies them to the
register file and back, and leaves the copies there. A function further up that does keep its values
in the register file would then find them changed. This puts the old values back after each such call.

Usage: keep_shared_registers.py generated/default
"""
import pathlib
import re
import sys

CALL = re.compile(
    r"(?P<out>(?:^\tctx\.(?:[rfv]\d+) = [rfv]\d+;\n)+)"
    r"(?P<call>(?:^\t(?!ctx\.[rfv]\d+ = [rfv]\d+;)[^\n]*\n){1,6}?)"
    r"(?P<back>(?:^\t[rfv]\d+ = ctx\.[rfv]\d+;\n)+)",
    re.M,
)
OUT = re.compile(r"^\tctx\.([rfv]\d+) = \1;$", re.M)
BACK = re.compile(r"^\t([rfv]\d+) = ctx\.\1;$", re.M)


def keep(match):
    out = OUT.findall(match["out"])
    # r0, r11 and r12 only go out: a callee may take them, and they are not kept across calls.
    back = BACK.findall(match["back"])
    if not set(back) <= set(out):
        raise SystemExit("A call copies back registers that it did not copy out")
    save = "".join(f"\tconst auto kept_{r} = ctx.{r};\n" for r in back)
    restore = "".join(f"\tctx.{r} = kept_{r};\n" for r in back)
    return "\t{\n" + save + match[0] + restore + "\t}\n"


def convert(text):
    text, calls = CALL.subn(keep, text)
    # Every register that comes back must have been put right.
    if len(BACK.findall(text)) != len(re.findall(r"^\tctx\.[rfv]\d+ = kept_", text, re.M)):
        raise SystemExit("A call that shares registers has an unknown form")
    return text, calls


def main(folder):
    total = 0
    files = sorted(pathlib.Path(folder).glob("*_recomp.*.cpp"))
    if not files:
        raise SystemExit(f"No translated code in {folder}")
    for path in files:
        text = path.read_text()
        if "kept_r" in text:
            raise SystemExit("Already done")
        text, calls = convert(text)
        if calls:
            path.write_text(text)
            total += calls
    print(f"{total} calls keep the shared registers")


if __name__ == "__main__":
    main(sys.argv[1])
