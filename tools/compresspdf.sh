#!/usr/bin/env bash
#
# compresspdf — compress a PDF, keeping quality as high as possible.
#
# Runs as a CLI program (not sourced). Guarantees a size cap when asked, otherwise
# does best-effort compression. See --help for usage.
#
# Strategy:
#   - If a target is set and the input already fits (and no grayscale), copy as-is.
#   - Try a vector-preserving Ghostscript pass first (keeps selectable text).
#   - If that still overshoots the target, rasterize the pages and search the
#     resolution for the highest DPI that fits, lowering JPEG quality only if needed.
#
# Exit codes: 0 ok · 1 runtime/compression failure · 2 usage error.

set -euo pipefail
shopt -s inherit_errexit 2> /dev/null || true # bash < 4.4 lacks it; harmless if absent

PROG=${0##*/}

# --- config consumed by render() (set in main) ---
WORK=""            # temp dir (also referenced by the cleanup trap)
INPUT=""           # input PDF path
REASM=""           # image->pdf reassembler: img2pdf | magick | convert
JPEG_DEVICE="jpeg" # gs raster device: jpeg (colour) | jpeggray (grayscale)

usage() {
  cat << EOF
compresspdf — compress a PDF, keeping quality as high as possible.

Usage:
  $PROG <input.pdf> [options]

Options:
  -o, --output FILE        output path (default: <input>-compressed.pdf)
  -t, --target-size SIZE   size cap: a number with an optional unit, or 'any'
                           (default: any — best-effort compression, no hard cap)
                           e.g. 2MB, 1.5mib, 512k, 2G, 800000
                           decimal k/m/g = 1000^n; binary ki/mi/gi = 1024^n; case-insensitive
  -d, --dpi N              max DPI for the rasterization search (default: 300; range 40-2400)
  -q, --quality N          starting JPEG quality, 1-100 (default: 82)
  -g, --grayscale          convert the output to grayscale
  -h, --help               show this help and exit

Long options also accept '=': --output=out.pdf, --target-size=2mb, etc.

Examples:
  $PROG report.pdf                          # best-effort -> report-compressed.pdf
  $PROG report.pdf -t 2MB                    # guarantee <= 2 MB
  $PROG scan.pdf -t 5mib -g -o small.pdf     # <= 5 MiB, grayscale, custom output
  $PROG poster.pdf -t 1M --dpi 200 -q 70     # cap DPI at 200, start quality 70
EOF
}

err() { printf '%s: %s\n' "$PROG" "$*" >&2; }
die() {
  err "$*"
  echo "Try '$PROG --help' for usage." >&2
  exit 2
} # usage/validation error
fail() {
  err "$*"
  exit 1
} # runtime failure

# --to=iec-i labels binary magnitudes with binary units: 5000000 -> "4.8MiB". With plain
# --to=iec it printed "4.8MB", which reads as if the tool had altered the user's "5MB".
human() { numfmt --to=iec-i --suffix=B "$1" 2> /dev/null || printf '%sB' "$1"; }

filesize() { # portable byte size: GNU stat -> BSD stat -> wc
  local s
  s=$(stat -c %s "$1" 2> /dev/null) || s=$(stat -f %z "$1" 2> /dev/null) ||
    s=$(wc -c < "$1" 2> /dev/null) || s=""
  printf '%s' "${s//[[:space:]]/}"
}

size_to_bytes() { # expects an already-validated size spec; echoes integer bytes
  printf '%s' "$1" | LC_ALL=C awk '{
    s=$0; u="";
    if (match(s, /[KkMmGg]i?[Bb]?$/)) { u=substr(s,RSTART); s=substr(s,1,RSTART-1) }
    n=s+0; ui=toupper(u); mult=1;
    if      (ui ~ /^K/) mult=(ui ~ /I/)?1024:1000;
    else if (ui ~ /^M/) mult=(ui ~ /I/)?1048576:1000000;
    else if (ui ~ /^G/) mult=(ui ~ /I/)?1073741824:1000000000;
    printf "%d", n*mult
  }'
}

# render at dpi=$1 quality=$2 -> writes $WORK/out.pdf, echoes its size in bytes, or returns 1
render() {
  local d=$1 q=$2
  rm -f -- "$WORK"/p-*.jpg "$WORK/out.pdf"
  gs -q -dNOPAUSE -dBATCH -dSAFER -sDEVICE="$JPEG_DEVICE" -dJPEGQ="$q" -r"$d" \
    -dTextAlphaBits=4 -dGraphicsAlphaBits=4 \
    -sOutputFile="$WORK/p-%04d.jpg" "$INPUT" > /dev/null 2>&1 || return 1
  case "$REASM" in
    img2pdf) img2pdf --output "$WORK/out.pdf" "$WORK"/p-*.jpg > /dev/null 2>&1 || return 1 ;;
    magick) magick "$WORK"/p-*.jpg "$WORK/out.pdf" > /dev/null 2>&1 || return 1 ;;
    convert) convert "$WORK"/p-*.jpg "$WORK/out.pdf" > /dev/null 2>&1 || return 1 ;;
  esac
  [[ -s "$WORK/out.pdf" ]] || return 1
  filesize "$WORK/out.pdf"
}

main() {
  local output="" target="any" max_dpi=300 quality=82 grayscale=0
  local -a pos=()

  # ---------- parse arguments (supports "-o v", "--output v", "--output=v") ----------
  while (($#)); do
    case "$1" in
      -h | --help)
        usage
        exit 0
        ;;
      -o | --output)
        [[ $# -ge 2 ]] || die "option '$1' requires a value"
        output=$2
        shift 2
        ;;
      --output=*)
        output=${1#*=}
        shift
        ;;
      -t | --target-size)
        [[ $# -ge 2 ]] || die "option '$1' requires a value"
        target=$2
        shift 2
        ;;
      --target-size=*)
        target=${1#*=}
        shift
        ;;
      -d | --dpi)
        [[ $# -ge 2 ]] || die "option '$1' requires a value"
        max_dpi=$2
        shift 2
        ;;
      --dpi=*)
        max_dpi=${1#*=}
        shift
        ;;
      -q | --quality)
        [[ $# -ge 2 ]] || die "option '$1' requires a value"
        quality=$2
        shift 2
        ;;
      --quality=*)
        quality=${1#*=}
        shift
        ;;
      -g | --grayscale)
        grayscale=1
        shift
        ;;
      --)
        shift
        while (($#)); do
          pos+=("$1")
          shift
        done
        ;;
      -*) die "unknown option: $1" ;;
      *)
        pos+=("$1")
        shift
        ;;
    esac
  done

  # ---------- validate ----------
  ((${#pos[@]} >= 1)) || die "no input PDF given"
  ((${#pos[@]} == 1)) || die "expected one input file, got ${#pos[@]}: ${pos[*]}"
  INPUT=${pos[0]}
  [[ $INPUT == [-@%]* ]] && INPUT=./$INPUT # to gs: an option, a file of arguments, a device
  [[ -f $INPUT ]] || die "input file not found: $INPUT"
  [[ -r $INPUT ]] || die "input file not readable: $INPUT"
  command -v gs > /dev/null 2>&1 || fail "ghostscript (gs) not found on PATH"

  # Strip the extension only when the *basename* has one. A bare "${INPUT%.*}" cuts at
  # the last dot anywhere in the path, so "proj.v2/scan" would land in the parent as
  # "proj-compressed.pdf" instead of beside its input.
  if [[ -z $output ]]; then
    if [[ ${INPUT##*/} == *.* ]]; then
      output="${INPUT%.*}-compressed.pdf"
    else
      output="${INPUT}-compressed.pdf"
    fi
  fi
  [[ ! -d $output ]] || die "output path is a directory: $output"
  [[ ! $INPUT -ef $output ]] || die "refusing to overwrite the input file; choose a different --output"

  # target: 'any' means no cap; otherwise validate the format and convert to bytes
  local target_bytes=0
  local trimmed=$target
  trimmed=${trimmed#"${trimmed%%[![:space:]]*}"} # ltrim
  trimmed=${trimmed%"${trimmed##*[![:space:]]}"} # rtrim
  if [[ ${trimmed,,} != any ]]; then
    if [[ ! $trimmed =~ ^[0-9]+([.][0-9]+)?([KkMmGg]i?)?[Bb]?$ ]]; then
      die "invalid target size: '$target'
  expected a number with an optional unit, e.g. 2MB, 1.5mib, 512k, 2G, 800000, or 'any'
  (decimal k/m/g = 1000^n; binary ki/mi/gi = 1024^n; case-insensitive)"
    fi
    target_bytes=$(size_to_bytes "$trimmed")
    { [[ $target_bytes =~ ^[0-9]+$ ]] && ((target_bytes > 0)); } ||
      die "invalid target size: '$target' (must be greater than zero)"
  fi

  # Validate digits first, then force base-10 (so "040" is 40, not octal 32, and
  # "08"/"09" don't blow up bash's octal arithmetic), then range-check.
  [[ $max_dpi =~ ^[0-9]+$ ]] || die "invalid --dpi: '$max_dpi' (integer between 40 and 2400)"
  max_dpi=$((10#$max_dpi))
  ((max_dpi >= 40 && max_dpi <= 2400)) || die "invalid --dpi: '$max_dpi' (integer between 40 and 2400)"
  [[ $quality =~ ^[0-9]+$ ]] || die "invalid --quality: '$quality' (integer between 1 and 100)"
  quality=$((10#$quality))
  ((quality >= 1 && quality <= 100)) || die "invalid --quality: '$quality' (integer between 1 and 100)"

  ((grayscale)) && JPEG_DEVICE=jpeggray || JPEG_DEVICE=jpeg

  # ---------- workspace + cleanup ----------
  # Reap work dirs orphaned by runs that died with no chance to clean up (SIGKILL, the
  # OOM killer, power loss); the traps below cover every catchable signal. Only those
  # that hold the process id of a run, which has ended; and not within the hour, as
  # another container's process cannot be seen from here.
  local old
  for old in "${TMPDIR:-/tmp}"/compresspdf.??????; do
    if [[ -s $old/.pid && -n $(find "$old" -maxdepth 0 -mmin +60) ]] && ! kill -0 "$(< "$old/.pid")" 2> /dev/null; then
      rm -rf -- "$old" 2> /dev/null || true
    fi
  done
  WORK=$(mktemp -d "${TMPDIR:-/tmp}/compresspdf.XXXXXX") ||
    fail "could not create a temp directory under ${TMPDIR:-/tmp}"
  echo $$ > "$WORK/.pid"
  # EXIT removes the workspace on every path, including death by a caught signal.
  # INT/TERM must *terminate*: a handler that merely cleans up and returns lets the
  # script resume with its workspace already deleted, so a Ctrl-C surfaces as a bogus
  # "rasterization failed" and exit 1. Re-raising after removing the trap reports the
  # conventional 128+N status (130/143) and still runs the EXIT trap.
  trap 'rm -rf -- "${WORK:-}"' EXIT
  trap 'trap - INT; kill -s INT $$' INT
  trap 'trap - TERM; kill -s TERM $$' TERM

  local insize
  insize=$(filesize "$INPUT")
  [[ $insize =~ ^[0-9]+$ ]] || fail "could not determine input size"

  local gtag=""
  ((grayscale)) && gtag="  [grayscale]"
  if ((target_bytes > 0)); then
    printf 'input:  %s (%s)\ntarget: <= %s%s\n' "$INPUT" "$(human "$insize")" "$(human "$target_bytes")" "$gtag"
  else
    printf 'input:  %s (%s)\ntarget: any (best-effort)%s\n' "$INPUT" "$(human "$insize")" "$gtag"
  fi

  # ---------- Tier 0: already under target (skip when grayscale, which needs a re-encode) ----------
  if ((target_bytes > 0 && grayscale == 0)) && ((insize <= target_bytes)); then
    cp -f -- "$INPUT" "$output" || fail "could not write '$output'"
    printf '→ %s (%s)  [already under target, copied]\n' "$output" "$(human "$insize")"
    exit 0
  fi

  # ---------- Tier 1: vector-preserving (keeps selectable text) ----------
  local t1="$WORK/t1.pdf"
  local -a gray_pdf=()
  ((grayscale)) && gray_pdf=(-sColorConversionStrategy=Gray -dProcessColorModel=/DeviceGray)
  # No -q: it names each page it reads. Of a file it cannot read -- no PDF, or one protected by a
  # password -- it still makes a PDF, with no page, and for the second exits 0.
  gs -dNOPAUSE -dBATCH -dSAFER -sDEVICE=pdfwrite \
    -dCompatibilityLevel=1.5 -dPDFSETTINGS=/ebook \
    -dDetectDuplicateImages=true -dCompressFonts=true -dSubsetFonts=true \
    -dDownsampleColorImages=true -dColorImageResolution=150 -dColorImageDownsampleType=/Bicubic \
    -dDownsampleGrayImages=true -dGrayImageResolution=150 -dGrayImageDownsampleType=/Bicubic \
    -dDownsampleMonoImages=true -dMonoImageResolution=300 -dMonoImageDownsampleType=/Subsample \
    "${gray_pdf[@]}" \
    -sOutputFile="$t1" "$INPUT" > "$WORK/gs.log" 2>&1 || rm -f -- "$t1"
  grep -q "^Page [0-9]" "$WORK/gs.log" ||
    fail "ghostscript read no page of '$INPUT': is it a PDF, and without a password?"

  # It repairs what it can, and leaves out the rest.
  if grep -qE '\*\*\*\* |^GPL Ghostscript .*[Ee]rror' "$WORK/gs.log"; then
    err "warning: '$INPUT' is damaged: compare the result before you delete it"
  fi

  local gtext="vector-preserving, text selectable"
  ((grayscale)) && gtext="vector-preserving, grayscale, text selectable"
  if [[ -s $t1 ]]; then
    local t1size
    t1size=$(filesize "$t1")
    if ((target_bytes == 0 && grayscale == 0 && t1size >= insize)); then
      cp -f -- "$INPUT" "$output" || fail "could not write '$output'"
      printf '→ %s (%s)  [no smaller when compressed, copied]\n' "$output" "$(human "$insize")"
      exit 0
    fi
    if ((target_bytes == 0)) || { [[ $t1size =~ ^[0-9]+$ ]] && ((t1size <= target_bytes)); }; then
      mv -f -- "$t1" "$output" || fail "could not write '$output'"
      printf '→ %s (%s)  [%s]\n' "$output" "$(human "$t1size")" "$gtext"
      exit 0
    fi
    printf '  tier1 (vector-preserving) = %s > target — rasterizing…\n' "$(human "$t1size")"
  elif ((target_bytes == 0)); then
    fail "compression failed (ghostscript produced no output)"
  fi

  # ---------- Tier 2: rasterize + DPI search (only reached when a cap is set) ----------
  if command -v img2pdf > /dev/null 2>&1; then
    REASM=img2pdf
  elif command -v magick > /dev/null 2>&1; then
    REASM=magick
  elif command -v convert > /dev/null 2>&1; then
    REASM=convert
  else fail "need img2pdf (pip install img2pdf) or ImageMagick for rasterization"; fi

  local -r DPI_FLOOR=40 STEP=6 REF_DPI=100
  local best="$WORK/best.pdf" bestdpi=0 bestsize=0 sz d est ref_sz

  ref_sz=$(render "$REF_DPI" "$quality") || ref_sz=""
  [[ -n $ref_sz ]] || fail "rasterization failed (gs/$REASM)"

  # size grows ~ quadratically with DPI, so one probe jumps us near the right DPI
  est=$(LC_ALL=C awk -v r="$REF_DPI" -v s="$ref_sz" -v t="$target_bytes" -v mx="$max_dpi" -v fl="$DPI_FLOOR" 'BEGIN{
    d = r * sqrt(t/s) * 0.97;
    if (d < fl) d = fl; if (d > mx) d = mx; printf "%d", d
  }')
  [[ $est =~ ^[0-9]+$ ]] || fail "internal error computing DPI estimate"

  if ((est == REF_DPI && ref_sz <= target_bytes)); then
    cp -f -- "$WORK/out.pdf" "$best" || fail "could not write temp file"
    bestdpi=$REF_DPI
    bestsize=$ref_sz
  fi

  sz=$(render "$est" "$quality") || sz=""
  if [[ -n $sz ]] && ((sz <= target_bytes)); then # fits: climb for more quality
    cp -f -- "$WORK/out.pdf" "$best" || fail "could not write temp file"
    bestdpi=$est
    bestsize=$sz
    d=$est
    while ((d + STEP <= max_dpi)); do
      d=$((d + STEP))
      sz=$(render "$d" "$quality") || sz=""
      if [[ -n $sz ]] && ((sz <= target_bytes)); then
        cp -f -- "$WORK/out.pdf" "$best" || fail "could not write temp file"
        bestdpi=$d
        bestsize=$sz
      else break; fi
    done
  else # overshoots: step down until it fits
    d=$est
    while ((d - STEP >= DPI_FLOOR)); do
      d=$((d - STEP))
      sz=$(render "$d" "$quality") || sz=""
      if [[ -n $sz ]] && ((sz <= target_bytes)); then
        cp -f -- "$WORK/out.pdf" "$best" || fail "could not write temp file"
        bestdpi=$d
        bestsize=$sz
        break
      fi
    done
  fi

  # ---------- floor still too big? drop JPEG quality at the floor DPI ----------
  if ((bestdpi == 0)); then
    local q
    for q in 70 60 50 40; do
      ((q < quality)) || continue
      sz=$(render "$DPI_FLOOR" "$q") || sz=""
      if [[ -n $sz ]] && ((sz <= target_bytes)); then
        cp -f -- "$WORK/out.pdf" "$best" || fail "could not write temp file"
        bestdpi=$DPI_FLOOR
        bestsize=$sz
        quality=$q
        break
      fi
    done
  fi

  # ---------- publish ----------
  local gtag2=""
  ((grayscale)) && gtag2=", grayscale"
  if ((bestdpi > 0)); then
    mv -f -- "$best" "$output" || fail "could not write '$output'"
    printf '→ %s (%s)  [rasterized @ %s dpi, q%s%s]\n' "$output" "$(human "$bestsize")" "$bestdpi" "$quality" "$gtag2"
    exit 0
  fi

  # target genuinely unreachable — emit the smallest we can produce, warn, exit 1
  local minq=40
  ((minq < quality)) || minq=$quality
  sz=$(render "$DPI_FLOOR" "$minq") || sz=""
  if [[ -n $sz ]]; then
    mv -f -- "$WORK/out.pdf" "$output" || fail "could not write '$output'"
    err "target unreachable; wrote smallest achievable = $(human "$sz") to $output"
    exit 1
  fi
  fail "compression failed"
}

# Run only when executed, not when sourced (prevents accidental runs on `source`).
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  main "$@"
fi
