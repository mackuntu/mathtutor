"""Run the photo grader's real Claude transcription on local photos.

Used for the spec's accuracy check. Calls the Claude API (about 4 cents per
photo) with ANTHROPIC_API_KEY from the environment or .env. Needs no database.

    python scripts/grade_photo.py sheet1.jpg                   # print what was read
    python scripts/grade_photo.py sheet1.jpg --case sheet1.json  # score against truth

A case file holds the answer key and what the kid really wrote (transcribed by
eye), one entry per problem in reading order:

    {"key": ["5", "3:05", ...], "truth": ["5", "3.05", ...]}

Photos must be JPEGs under 4 MB, e.g. `sips -s format jpeg -Z 2576 in.heic --out in.jpg`.
"""

import argparse
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from dotenv import load_dotenv  # noqa: E402

from src.grader import reader  # noqa: E402
from src.grader.matching import match_answer  # noqa: E402


def score(transcription, case):
    """Compare grader marks with marks from the true answers."""
    read = {a.number: a for a in transcription.answers}
    rows, agree, false_right = [], 0, 0
    for number, (key, truth) in enumerate(zip(case["key"], case["truth"]), start=1):
        answer = read.get(number)
        got = match_answer(
            answer.answer if answer else None,
            key,
            answer.confidence if answer else "low",
        )
        expected = match_answer(truth or None, key)
        agree += got == expected
        false_right += got == "right" and expected != "right"
        rows.append(
            (number, key, truth, answer.answer if answer else None, got, expected)
        )
    return rows, agree, false_right


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("photo", type=Path)
    parser.add_argument("--case", type=Path, help="JSON with 'key' and 'truth' lists")
    args = parser.parse_args()
    load_dotenv()

    try:
        transcription = reader.transcribe(args.photo.read_bytes())
    except reader.ReaderError as e:
        print(f"reader error ({e.code}): {e.message}", file=sys.stderr)
        return 1
    print(f"serial: {transcription.serial}")
    if not args.case:
        for a in transcription.answers:
            print(f"{a.number:3}  {a.answer!s:12} {a.confidence:4}  {a.box}")
        return 0

    rows, agree, false_right = score(transcription, json.loads(args.case.read_text()))
    for number, key, truth, got_text, got, expected in rows:
        flag = "" if got == expected else "  <-- differs"
        print(
            f"{number:3}  key={key!s:8} truth={truth!s:8} read={got_text!s:8} "
            f"{got:5} (expected {expected}){flag}"
        )
    print(f"marks matching truth: {agree}/{len(rows)} ({100 * agree / len(rows):.1f}%)")
    print(f"wrong answers marked right: {false_right}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
