"""Fail-closed oracle for the real foobar physical-metadata classifier probe.

Only synthetic CI files are accepted; this never opens user media or writes tags.
The native C++ classifier must emit all expected state/missing/review fields.
"""
import argparse
import hashlib
from pathlib import Path


EXPECTED = {
    "ok": "OK",
    "artist_fallback": "OK",
    "empty": "EMPTY",
    "incomplete": "INCOMPLETE",
    "whitespace": "INCOMPLETE",
    "mismatch": "MISMATCH",
    "review": "REVIEW",
    "review_incomplete": "REVIEW",
    "review_empty_cue_ambiguous": "REVIEW",
    "mismatch_incomplete": "INCOMPLETE",
    "no_globals_single": "OK",
    "no_globals_empty": "EMPTY",
    "no_globals_different_single": "OK",
    "no_globals_artist_vector": "REVIEW",
    "no_globals_album_vector": "REVIEW",
    "no_globals_date_vector": "REVIEW",
    "no_globals_genre_vector": "REVIEW",
    "no_globals_fallback_vector": "REVIEW",
    "no_globals_unused_artist_vector": "OK",
    "no_globals_vector_incomplete": "REVIEW",
    "cue_tag_absent": "OK",
    "cue_tag_single": "OK",
    "cue_tag_mismatch": "MISMATCH",
    "cue_tag_multiple": "REVIEW",
    "cue_tag_multiple_incomplete": "REVIEW",
    "cue_tag_multiple_physical_vector": "REVIEW",
    "cue_tag_single_empty_physical": "EMPTY",
    "cue_tag_multiple_empty_physical": "REVIEW",
    "cue_tag_empty": "REVIEW",
    "cue_tag_whitespace": "REVIEW",
    "cue_structure_no_globals": "OK",
    "cue_structure_two_tracks": "OK",
    "cue_structure_multifile_reset": "OK",
    "cue_structure_pregap": "OK",
    "cue_structure_no_tracks": "REVIEW",
    "cue_structure_no_file": "REVIEW",
    "cue_structure_bad_file_type": "REVIEW",
    "cue_structure_no_index": "REVIEW",
    "cue_structure_unknown_item": "REVIEW",
    "cue_structure_duplicate_track": "REVIEW",
    "cue_structure_descending_tracks": "REVIEW",
    "cue_structure_bad_index_order": "REVIEW",
    "cue_structure_no_audio": "REVIEW",
    "cue_structure_no_tracks_empty_physical": "REVIEW",
    "cue_structure_no_tracks_incomplete": "REVIEW",
    "cue_structure_no_tracks_mismatch": "REVIEW",
}


def require(condition: bool, message: str) -> None:
    if not condition:
        raise AssertionError(message)


def sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("report", type=Path)
    parser.add_argument("baseline", type=Path)
    parser.add_argument("fixture", type=Path)
    args = parser.parse_args()

    require(args.fixture.name == "track-01.mp3", "Unrecognized fixture")
    require(args.baseline.name == "track-01.mp3.before", "Unrecognized baseline")
    require(args.report.name == "track-01.mp3.metadata-isolation-probe.txt", "Unrecognized report")
    require(args.report.parent == args.fixture.parent == args.baseline.parent, "Nonlocal probe inputs")
    require(sha256(args.fixture) == sha256(args.baseline), "Read-only classifier changed synthetic media")

    rows = {}
    for line in args.report.read_text(encoding="utf-8-sig").splitlines():
        if not line.strip():
            continue
        require("=" in line, "Malformed classifier report")
        key, value = line.split("=", 1)
        require(key not in rows, "Duplicate classifier report key")
        rows[key] = value

    require(rows.get("write_result") == "read_only_classifier", "Wrong real host probe")
    expected_keys = {"write_result"}
    for case, status in EXPECTED.items():
        for suffix in ("status", "missing", "differences", "review"):
            expected_keys.add(f"{case}_{suffix}")
        if case.startswith(("cue_tag_", "cue_structure_")):
            for suffix in ("artist", "album_artist", "album", "date", "genre",
                           "cue_artist", "cue_album", "cue_date", "cue_genre"):
                expected_keys.add(f"{case}_{suffix}")
        require(rows.get(f"{case}_status") == status, f"{case}: wrong production classifier status")
    require(set(rows) == expected_keys, "Missing or unexpected real-host audit classifier outputs")

    def contains(case: str, suffix: str, phrase: str) -> None:
        require(phrase in rows[f"{case}_{suffix}"], f"{case}: missing {suffix} evidence")

    def empty(case: str, suffix: str) -> None:
        require(rows[f"{case}_{suffix}"] == "", f"{case}: unexpected {suffix}")

    for case in ("ok", "artist_fallback", "empty", "incomplete", "whitespace",
                 "mismatch", "review", "review_incomplete",
                 "review_empty_cue_ambiguous", "mismatch_incomplete"):
        if case not in ("review", "review_incomplete", "review_empty_cue_ambiguous"):
            empty(case, "review")
    for case in ("ok", "artist_fallback", "empty", "incomplete", "whitespace",
                 "review", "review_incomplete", "review_empty_cue_ambiguous"):
        empty(case, "differences")
    for case in ("ok", "artist_fallback", "mismatch", "review"):
        empty(case, "missing")
    contains("empty", "missing", "ARTIST / ALBUM ARTIST")
    contains("empty", "missing", "DATE")
    contains("incomplete", "missing", "GENRE")
    contains("whitespace", "missing", "DATE")
    contains("mismatch", "differences", "GENRE")
    contains("review", "review", "GENRE")
    contains("review_incomplete", "missing", "DATE")
    contains("review_incomplete", "review", "GENRE")
    contains("review_empty_cue_ambiguous", "missing", "DATE")
    contains("review_empty_cue_ambiguous", "review", "GENRE")
    contains("mismatch_incomplete", "missing", "DATE")
    contains("mismatch_incomplete", "differences", "GENRE")
    for case in ("no_globals_single", "no_globals_different_single", "no_globals_unused_artist_vector"):
        for suffix in ("missing", "differences", "review"):
            empty(case, suffix)
    for case, reason in (
        ("no_globals_artist_vector", "ARTIST / ALBUM ARTIST"),
        ("no_globals_album_vector", "ALBUM"),
        ("no_globals_date_vector", "DATE"),
        ("no_globals_genre_vector", "GENRE"),
        ("no_globals_fallback_vector", "ARTIST / ALBUM ARTIST"),
        ("no_globals_vector_incomplete", "GENRE"),
    ):
        require(rows[f"{case}_review"] == reason, f"{case}: wrong physical review reason")
        empty(case, "differences")
        if case != "no_globals_vector_incomplete":
            empty(case, "missing")
    contains("no_globals_vector_incomplete", "missing", "DATE")
    contains("no_globals_empty", "missing", "ARTIST / ALBUM ARTIST")
    contains("no_globals_empty", "missing", "DATE")
    empty("no_globals_empty", "review")
    empty("no_globals_empty", "differences")
    for case in (c for c in EXPECTED if c.startswith("cue_tag_")):
        no_physical = case.endswith("_empty_physical")
        expected_fields = {
            "artist": "",
            "album_artist": "" if no_physical else "Audit Artist",
            "album": "" if no_physical else "Audit Album",
            "date": "" if no_physical or case == "cue_tag_multiple_incomplete" else "2026",
            "genre": "" if no_physical else "House" if case == "cue_tag_mismatch" else
                     "Trance | House" if case == "cue_tag_multiple_physical_vector" else "Trance",
        }
        for field, value in expected_fields.items():
            require(rows[f"{case}_{field}"] == value, f"{case}: lost physical {field}")
        unique = case in ("cue_tag_single", "cue_tag_mismatch", "cue_tag_single_empty_physical")
        for field, value in (("cue_artist", "Audit Artist"), ("cue_album", "Audit Album"),
                             ("cue_date", "2026"), ("cue_genre", "Trance")):
            require(rows[f"{case}_{field}"] == (value if unique else ""),
                    f"{case}: unsafe or missing {field}")
        if case.startswith("cue_tag_multiple"):
            require(rows[f"{case}_review"] == "Physical CUESHEET has multiple values",
                    f"{case}: lost Cue cardinality review")
        elif case in ("cue_tag_empty", "cue_tag_whitespace"):
            require(rows[f"{case}_review"] == "Physical CUESHEET is empty", f"{case}: empty Cue accepted")
        else:
            empty(case, "review")
        if no_physical:
            for field in ("ARTIST / ALBUM ARTIST", "ALBUM", "DATE", "GENRE"):
                contains(case, "missing", field)
        elif case == "cue_tag_multiple_incomplete":
            require(rows[f"{case}_missing"] == "DATE", "Ambiguous Cue hid a missing physical DATE")
        else:
            empty(case, "missing")
        if case == "cue_tag_mismatch":
            require(rows[f"{case}_differences"] == "GENRE", "Unique Cue comparison stopped working")
        else:
            empty(case, "differences")
    for case in (c for c in EXPECTED if c.startswith("cue_structure_")):
        no_physical = case.endswith("_empty_physical")
        expected_fields = {
            "artist": "",
            "album_artist": "" if no_physical else "Audit Artist",
            "album": "" if no_physical else "Audit Album",
            "date": "" if no_physical or case.endswith("_incomplete") else "2026",
            "genre": "" if no_physical else "House" if case.endswith("_mismatch") else "Trance",
        }
        for field, value in expected_fields.items():
            require(rows[f"{case}_{field}"] == value, f"{case}: lost physical {field}")
        for field, value in (("cue_artist", "Audit Artist"), ("cue_album", "Audit Album"),
                             ("cue_date", "2026"), ("cue_genre", "Trance")):
            require(rows[f"{case}_{field}"] == ("" if case == "cue_structure_no_globals" else value),
                    f"{case}: lost global Cue comparison {field}")
        if EXPECTED[case] == "OK":
            empty(case, "review")
        else:
            reason = "CUESHEET has no audio tracks" if case.startswith("cue_structure_no_tracks") or (
                case == "cue_structure_no_audio") else "CUESHEET structure (foobar2000 parser)"
            require(rows[f"{case}_review"] == reason, f"{case}: wrong native Cue review reason")
        if no_physical:
            require(rows[f"{case}_missing"] == "ARTIST / ALBUM ARTIST, ALBUM, DATE, GENRE",
                    f"{case}: lost physical completeness")
        elif case.endswith("_incomplete"):
            require(rows[f"{case}_missing"] == "DATE", f"{case}: lost missing DATE")
        else:
            empty(case, "missing")
        if case.endswith("_mismatch"):
            require(rows[f"{case}_differences"] == "GENRE", f"{case}: lost GENRE difference")
        else:
            empty(case, "differences")
    print("REAL_HOST_PHYSICAL_AUDIT_CUE_STRUCTURE=PASS")
    print("REAL_HOST_PHYSICAL_AUDIT_CUE_CARDINALITY=PASS")
    print("REAL_HOST_PHYSICAL_AUDIT_CLASSIFIER_PRECEDENCE=PASS")
    print("REAL_HOST_PHYSICAL_AUDIT_NO_GLOBAL_CUE_VECTORS=PASS")


if __name__ == "__main__":
    main()
