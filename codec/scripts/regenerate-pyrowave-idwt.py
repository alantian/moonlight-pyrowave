#!/usr/bin/env python3
"""Refresh only PyroWave's embedded inverse-DWT compute programs (idwt.comp).

Run in the development container with glslangValidator, spirv-opt and spirv-val on PATH.
slangmosh.json builds idwt as PRECISION (0..2) x FP16 (0..1); slangmosh stored the six
variants as four SPIR-V programs (aliases where the defines compile to the same code). Every
variant is recompiled from shaders/idwt.comp, the alias structure must stay the same, and the
four programs replace their contiguous bank range. Zero words pad that range so that every
later program keeps its eight-word row alignment (later rows stay textually identical; only
their offsets move). Descriptor bindings and push constants are unchanged; the specialization
constant mask in the four idwt reflection entries is set to --spec-mask (default 7: DCShift,
RangeScale, LowpassOnly). All other programs and reflection bytes are preserved.
Use --shaders PATH to update another tree's shaders directory (default: codec/src/shaders).
"""
import argparse
from pathlib import Path
import re
import struct
import subprocess
import tempfile


def compile_variant(shaders, precision, fp16, directory):
    # slangmosh (shaderc) resolves #include without the GLSL extension; glslang wants it requested.
    source = (shaders / "idwt.comp").read_text()
    if "GL_GOOGLE_include_directive" not in source:
        source = re.sub(r"(#version[^\n]*\n)", r"\1#extension GL_GOOGLE_include_directive : require\n",
                        source, count=1)
    staged = Path(directory) / "idwt.comp"
    staged.write_text(source)
    raw = Path(directory) / f"idwt-{precision}-{fp16}.raw.spv"
    out = Path(directory) / f"idwt-{precision}-{fp16}.spv"
    subprocess.run(["glslangValidator", "-V", "--target-env", "vulkan1.1", "-g0",
                    f"-DPRECISION={precision}", f"-DFP16={fp16}", f"-I{shaders}",
                    str(staged), "-o", str(raw)], check=True, stdout=subprocess.DEVNULL)
    subprocess.run(["spirv-opt", "--target-env=vulkan1.1", "-O", str(raw), "-o", str(out)], check=True)
    subprocess.run(["spirv-val", "--target-env", "vulkan1.1", str(out)], check=True)
    data = out.read_bytes()
    return struct.unpack(f"<{len(data) // 4}I", data)


def main():
    root = Path(__file__).resolve().parent.parent
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--shaders", type=Path, default=root / "src/shaders")
    parser.add_argument("--spec-mask", type=int, default=7)
    args = parser.parse_args()
    shaders = args.shaders.resolve()
    header = shaders / "slangmosh.hpp"
    text = header.read_text()
    bank_match = re.search(r"static const uint32_t spirv_bank\[\] =\s*\{(.*?)\n\};", text, re.S)
    reflection_match = re.search(r"static const uint8_t reflection_bank\[\] =\s*\{(.*?)\n\};", text, re.S)
    if not bank_match or not reflection_match:
        raise RuntimeError("Unrecognized slangmosh bank format")
    words = [int(x, 16) for x in re.findall(r"0x([0-9a-fA-F]+)", bank_match[1])]
    reflection = bytearray(int(x, 16) for x in re.findall(r"0x([0-9a-fA-F]+)", reflection_match[1]))

    pattern = (r"if \(resolver\(\"idwt\", \"FP16\"\) == (\d)\)\s*\{\s*"
               r"layout\.unserialize\(reflection_bank \+ (\d+), (\d+)\);\s*"
               r"this->idwt\[(\d)\] = device\.request_program\(spirv_bank \+ (\d+), (\d+), &layout\);")
    entries = list(re.finditer(pattern, text))
    if [(int(m[1]), int(m[4])) for m in entries] != [(f, p) for f in (0, 1) for p in (0, 1, 2)]:
        raise RuntimeError("Expected six idwt variants (FP16 0/1 x PRECISION 0..2)")

    # Original programs (bank offset -> byte size) and which variants alias each one.
    programs = {}
    for m in entries:
        offset, size = int(m[5]), int(m[6])
        if programs.setdefault(offset, size) != size or size % 4 or words[offset] != 0x07230203:
            raise RuntimeError("Inconsistent idwt bank entry")
    begin = min(programs)
    end = begin
    for offset in sorted(programs):
        if offset != end:
            raise RuntimeError("idwt programs are not contiguous in the bank")
        end += programs[offset] // 4
    old_groups = sorted(sorted((int(m[1]), int(m[4])) for m in entries if int(m[5]) == o) for o in programs)

    with tempfile.TemporaryDirectory(prefix="pyrowave-idwt-") as directory:
        binaries = {(int(m[1]), int(m[4])): compile_variant(shaders, int(m[4]), int(m[1]), directory)
                    for m in entries}
    unique = []
    for key in sorted(binaries, key=lambda k: min(int(m[5]) for m in entries if (int(m[1]), int(m[4])) == k)):
        if binaries[key] not in unique:
            unique.append(binaries[key])
    new_groups = sorted(sorted(k for k in binaries if binaries[k] == b) for b in unique)
    if new_groups != old_groups:
        raise RuntimeError(f"idwt variant aliasing changed: {old_groups} -> {new_groups}")

    region, new_offset = [], {}
    for binary in unique:
        new_offset[binary] = begin + len(region)
        region.extend(binary)
    padding = ((end - begin) - len(region)) % 8
    region.extend([0] * padding)
    delta = len(region) - (end - begin)
    words[begin:end] = region

    replacements = []
    for m in entries:
        binary = binaries[(int(m[1]), int(m[4]))]
        start, stop = m.span(5)[0], m.span(6)[1]
        replacements.append((start, stop, f"{new_offset[binary]}, {len(binary) * 4}"))
        reflection_offset, reflection_size = int(m[2]), int(m[3])
        if reflection_size != 348 or reflection[reflection_offset:reflection_offset + 8] != b"G\0R\0A\0\x07\0":
            raise RuntimeError("ResourceLayout version/size changed; regenerate with slangmosh")
        # ResourceLayout v7 ends in spec_constant_mask, bindless_set_mask.
        spec_offset = reflection_offset + reflection_size - 8
        old_mask, = struct.unpack_from("<I", reflection, spec_offset)
        if old_mask & ~args.spec_mask:
            raise RuntimeError(f"Unexpected specialization constants {old_mask:#x}")
        struct.pack_into("<I", reflection, spec_offset, args.spec_mask)
    idwt_spans = [(m.start(), m.end()) for m in entries]
    for pointer in re.finditer(r"spirv_bank \+ (\d+), (\d+)", text):
        if any(a <= pointer.start() < b for a, b in idwt_spans):
            continue
        offset, size = int(pointer[1]), int(pointer[2])
        if offset >= end:
            replacements.append((pointer.start(), pointer.end(), f"spirv_bank + {offset + delta}, {size}"))
        elif offset + size // 4 > begin:
            raise RuntimeError("Another shader overlaps the idwt bank range")

    def rows(values, count, fmt):
        return "\n" + "\n".join("\t" + ", ".join(fmt.format(x) for x in values[i:i + count]) + ","
                                for i in range(0, len(values), count))
    replacements.extend([
        (bank_match.start(1), bank_match.end(1), rows(words, 8, "0x{:08x}u")),
        (reflection_match.start(1), reflection_match.end(1), rows(reflection, 32, "0x{:02x}")),
    ])
    for start, stop, replacement in sorted(replacements, reverse=True):
        text = text[:start] + replacement + text[stop:]
    header.write_text(text)


if __name__ == "__main__":
    main()
