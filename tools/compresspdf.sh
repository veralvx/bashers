#!/usr/bin/env bash
#
# compresspdf — compress a PDF, keeping quality as high as possible.
#
# Runs as a CLI program (not sourced). Meets a size cap when asked, or fails; otherwise does
# best-effort compression. See --help for usage.
#
# Strategy (docs/tools.md says why); under a cap, the first that fits:
#   - The file as it is (not with grayscale).
#   - qpdf packs it anew, with no loss (not with grayscale).
#   - Ghostscript writes it anew, its images at 150 DPI, 1-bit ones at 300: text stays text.
#   - The same, with the highest resolution of the images that fits.
#   - Each page an image: again the highest DPI, then a lower JPEG quality.
#
# Exit codes: 0 ok · 1 runtime/compression failure · 2 usage error.

set -euo pipefail

# inherit_errexit, and an empty array under `set -u`, need Bash 4.4.
if ((BASH_VERSINFO[0] * 100 + BASH_VERSINFO[1] < 404)); then
  echo "needs Bash 4.4+ (this is ${BASH_VERSION})" >&2
  exit 1
fi
shopt -s inherit_errexit

PROG=${0##*/}

readonly DPI_MIN=40 DPI_MAX=2400

# --- set in main, read by the functions ---
INPUT=""     # input PDF path, as given
SOURCE=""    # the PDF that Ghostscript reads: the input, decrypted if it was not
OUTPUT=""    # where the result goes, a symlink followed
CAP=0        # size cap in bytes; 0 for none
QUALITY=82   # JPEG quality of the pages made images
GRAYSCALE=0  # 1 for grayscale
ASSEMBLER="" # makes a PDF of images: img2pdf | magick | convert
WORK=""      # temp dir
PARTIAL=""   # the output being written, beside its place
# --- set by the functions ---
SIZE="" # attempt: the size of what it made, empty if the resolution was too high to make it
DPI=0   # search: the resolution of best.pdf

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
  -d, --dpi N              max DPI of pages made into images (default: 300; range 40-2400)
  -q, --quality N          their starting JPEG quality, 1-100 (default: 82)
  -g, --grayscale          convert the output to grayscale
  -h, --help               show this help and exit

Long options also accept '=': --output=out.pdf, --target-size=2mb, etc.

To meet a cap, the resolution of the images is lowered first. If that is not enough, each page
becomes an image, and its text can no longer be selected. If nothing meets the cap, the smallest
result is written, and the exit status is 1.

The result says "copied" or "lossless" if nothing was lost. Otherwise the PDF was written anew: its
form fields became part of the page, and its tags for accessibility, its scripts and its protection
are gone. Signatures hold only in a copy.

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

fail_with_log() { # with the end of what the program said
  tail -n 5 -- "$WORK/log" >&2 || true
  fail "$*"
}

# rsync-backup's: `-o -g` is a forgotten value, not a file named "-g".
need_value() { # need_value FLAG VALUE-OR-EMPTY
  [[ -n $2 ]] || die "option '$1' requires a value"
  [[ $2 != -* ]] || die "option '$1' was given '$2', which looks like another option (a value like that goes after the long option and '=')"
}

# integer FLAG VALUE MIN MAX: echoes VALUE, in base 10 whatever its zeros
integer() {
  if [[ $2 =~ ^0*([0-9]{1,9})$ ]]; then
    local n=$((10#${BASH_REMATCH[1]}))
    if ((n >= $3 && n <= $4)); then
      printf '%d' "$n"
      return
    fi
  fi
  die "invalid $1: '$2' (integer between $3 and $4)"
}

# size_to_bytes SIZE: echoes the bytes, rounded down; fails if it is no size, or past 64 bits
size_to_bytes() {
  [[ $1 =~ ^[0-9]+([.][0-9]+)?([KkMmGg][Ii]?)?[Bb]?$ ]] || return 1
  local size=${1^^} bytes
  size=${size%B}
  bytes=$(LC_ALL=C numfmt --from=auto --round=down -- "${size/I/i}" 2> /dev/null) || return 1
  bytes=${bytes%.*} # with no unit, numfmt keeps the fraction
  ((${#bytes} <= 18)) || return 1
  printf '%d' "$((10#$bytes))"
}

# Binary units: 5000000 is "4.8MiB". As "4.8MB" it would read as if the user's "5MB" had changed.
human() { numfmt --to=iec-i --suffix=B -- "$1"; }

filesize() { stat -Lc %s -- "$1"; } # -L: of a symlink, the file's

# publish FILE: puts it at $OUTPUT, whole or not at all: written beside its place, as a move from
# another file system is a copy, and then renamed.
publish() {
  local mode
  PARTIAL=$(mktemp -- "$(dirname -- "$OUTPUT")/.compresspdf.XXXXXX") || fail "could not write '$OUTPUT'"
  cat -- "$1" > "$PARTIAL" || fail "could not write '$OUTPUT'"
  # The mode of the file it replaces; or a new file's, where others can do no more than with the input.
  if [[ -e $OUTPUT ]]; then
    mode=$(stat -c %a -- "$OUTPUT")
  else
    mode=$(printf '%o' "$((0666 & ~$(umask) & (0$(stat -Lc %a -- "$INPUT") | 0600)))")
  fi
  chmod "$mode" -- "$PARTIAL" 2> /dev/null || true # FAT can refuse it
  mv -fT -- "$PARTIAL" "$OUTPUT" || fail "could not write '$OUTPUT'"
  PARTIAL=""
}

# pack IN OUT [OPTION]...: writes the PDF anew with no loss, its objects compressed. qpdf's exit
# status: 3 for a file that it had to repair.
pack() { qpdf --object-streams=generate "${@:3}" -- "$1" "$2" >> "$WORK/log" 2>&1; }

# is_pdf FILE: whether it is one, if damaged or protected by a password
is_pdf() {
  local status=0
  qpdf --show-npages -- "$1" > /dev/null 2>&1 || status=$?
  ((status != 2)) || qpdf --requires-password -- "$1" > /dev/null 2>&1
}

# run_gs OUTPUT-NAME OPTION...: Ghostscript on the source. It must not be quiet: the log is what tells
# the pages it read and what it found wrong.
run_gs() {
  local work=${WORK//%/%%} # in an output's name, % is for the page number
  # Printed=false: what a screen shows. Else form fields and notes without the Print flag are lost.
  # TMPDIR: a signal would leave its temporary files.
  TMPDIR=$WORK gs -dNOPAUSE -dBATCH -dSAFER -dPrinted=false "${@:2}" \
    -sOutputFile="$work/$1" "$SOURCE" > "$WORK/log" 2>&1
}

pages_read() { grep -c '^Page [0-9]' "$WORK/log" || true; }

# rewrite DPI [THRESHOLD]: makes out.pdf, with its images at that resolution, 1-bit ones at twice it,
# if they have more than THRESHOLD times it. What is not set is as /ebook wants it.
rewrite() {
  local threshold=${2:-1}
  local -a options=(-sDEVICE=pdfwrite -dPDFSETTINGS=/ebook
    -dAutoRotatePages=/None # /ebook would turn a page to its text
    -dColorImageDownsampleType=/Bicubic -dColorImageResolution="$1" -dColorImageDownsampleThreshold="$threshold"
    -dGrayImageDownsampleType=/Bicubic -dGrayImageResolution="$1" -dGrayImageDownsampleThreshold="$threshold"
    -dMonoImageResolution="$((2 * $1))" -dMonoImageDownsampleThreshold="$threshold")
  ((GRAYSCALE == 0)) || options+=(-sColorConversionStrategy=Gray -dProcessColorModel=/DeviceGray)
  run_gs rewritten.pdf "${options[@]}" && [[ -s $WORK/rewritten.pdf ]] || return 1
  # Of a file with no page it is an empty PDF, which main refuses.
  (($(pages_read) == 0)) || pack "$WORK/rewritten.pdf" "$WORK/out.pdf" || (($? == 3))
}

# pages_as_images DPI: makes out.pdf of the pages as JPEGs of that resolution and $QUALITY. Returns
# 2 if a page has too many pixels for a JPEG.
pages_as_images() {
  local device=jpeg
  ((GRAYSCALE == 0)) || device=jpeggray
  rm -f -- "$WORK"/page-*.jpg
  # UseCropBox: else what the page's crop hides is shown
  run_gs page-%09d.jpg -sDEVICE="$device" -dJPEGQ="$QUALITY" -r"$1" -dUseCropBox \
    -dTextAlphaBits=4 -dGraphicsAlphaBits=4 || return 1
  # Ghostscript exits 0 for a page it could not draw, with the same words for too many pixels and for
  # a full disk.
  if grep -q 'Page drawing error' "$WORK/log"; then
    head -c 100000 /dev/zero > "$WORK/room" || return 1
    return 2
  fi
  local -a images=("$WORK"/page-*.jpg)
  ((${#images[@]} == $(pages_read))) || return 1
  case $ASSEMBLER in
    # its limit on pixels is against a hostile image: these are ours
    img2pdf) img2pdf --pillow-limit-break --output "$WORK/out.pdf" "${images[@]}" ;;
    *) "$ASSEMBLER" "${images[@]}" "$WORK/out.pdf" ;;
  esac >> "$WORK/log" 2>&1 || return 1 # its own 2 is no matter of pixels
}

# keep_smallest FILE: moves it to smallest.pdf, unless that is smaller
keep_smallest() {
  if [[ ! -e $WORK/smallest.pdf ]] || (($(filesize "$1") < $(filesize "$WORK/smallest.pdf"))); then
    mv -f -- "$1" "$WORK/smallest.pdf"
  fi
}

# attempt MAKE DPI: whether what MAKE makes at that resolution fits the cap. Then it is best.pdf. Ends
# the run if MAKE fails: that says nothing of the size.
attempt() {
  local status=0
  SIZE=""
  rm -f -- "$WORK/out.pdf"
  "$1" "$2" || status=$?
  ((status != 2)) || return 1
  if ((status != 0)) || [[ ! -s $WORK/out.pdf ]]; then
    fail_with_log "compression failed (${1//_/ }, at $2 dpi)"
  fi
  SIZE=$(filesize "$WORK/out.pdf")
  if ((SIZE > CAP)); then
    keep_smallest "$WORK/out.pdf"
    return 1
  fi
  mv -f -- "$WORK/out.pdf" "$WORK/best.pdf"
}

# search MAKE MAX: finds about the highest DPI, up to MAX, at which MAKE's PDF fits: within 3% if
# its size grows with the DPI. Fails if none does. best.pdf is that PDF, and $DPI its resolution.
search() {
  local make=$1 max=$2 low=$DPI_MIN high=$(($2 + 1)) low_size high_size="" step tries=0 dpi
  # The lowest first: it is the fastest, and the only one that says whether any fits.
  attempt "$make" "$low" || return 1
  low_size=$SIZE
  while
    step=$((low / 32 > 0 ? low / 32 : 1))
    ((high - low > step))
  do
    tries=$((tries + 1))
    # A size grows about as the square of the DPI: a guess on the line through the two known ones,
    # or through none and the lowest. For the PDFs that are not so, after four, the middle.
    dpi=$(LC_ALL=C awk -v l="$low" -v h="$high" -v ls="$low_size" -v hs="$high_size" -v cap="$CAP" \
      -v step="$step" -v max="$max" -v tries="$tries" 'BEGIN {
        if (tries > 4) d = h > max ? 2 * l : sqrt(l * h)
        else if (hs != "") d = sqrt(l * l + (cap - ls) / (hs - ls) * (h * h - l * l))
        else d = l * sqrt(cap / ls)
        top = h > max ? max : h - step # the maximum is worth a try of its own
        if (d > top) d = top
        if (d < l + step) d = l + step
        printf "%d", d
      }')
    if attempt "$make" "$dpi"; then
      low=$dpi low_size=$SIZE
    else
      high=$dpi high_size=$SIZE
    fi
  done
  DPI=$low
}

# remove_abandoned BASE: the workspaces of runs that SIGKILL ended, as typreview's: a run marks its
# own once it has locked it, so a marked one that is not locked is nobody's.
remove_abandoned() {
  local dir
  for dir in "$1"/compresspdf.??????; do
    [[ -d $dir && ! -L $dir && -O $dir && -f $dir/.compresspdf ]] || continue
    # In a subshell, whose end closes the descriptor.
    (exec 9< "$dir" && flock --nonblock 9 && rm -rf -- "$dir") || true
  done 2> /dev/null # another run may remove the same one
}

# finish FILE HOW: publishes the result, says how it was made, and ends
finish() {
  publish "$1"
  printf '→ %s (%s)  [%s]\n' "$OUTPUT" "$(human "$(filesize "$OUTPUT")")" "$2"
  exit 0
}

main() {
  local output target="any" max_dpi=300
  local -a pos=()

  # ---------- parse arguments (supports "-o v", "--output v", "--output=v") ----------
  while (($#)); do
    case "$1" in
      -h | --help)
        usage
        exit 0
        ;;
      -o | --output)
        need_value "$1" "${2-}"
        output=$2
        shift 2
        ;;
      --output=*)
        output=${1#*=}
        shift
        ;;
      -t | --target-size)
        need_value "$1" "${2-}"
        target=$2
        shift 2
        ;;
      --target-size=*)
        target=${1#*=}
        shift
        ;;
      -d | --dpi)
        need_value "$1" "${2-}"
        max_dpi=$2
        shift 2
        ;;
      --dpi=*)
        max_dpi=${1#*=}
        shift
        ;;
      -q | --quality)
        need_value "$1" "${2-}"
        QUALITY=$2
        shift 2
        ;;
      --quality=*)
        QUALITY=${1#*=}
        shift
        ;;
      -g | --grayscale)
        GRAYSCALE=1
        shift
        ;;
      --)
        shift
        pos+=("$@")
        break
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
  [[ $INPUT != - ]] || INPUT=./- # to stat and cat, the standard input
  [[ -f $INPUT ]] || die "input file not found: $INPUT"
  [[ -r $INPUT ]] || die "input file not readable: $INPUT"
  SOURCE=$INPUT
  # to gs and qpdf: else an option, a file of arguments, a device, a name without its first space
  [[ $INPUT == /* ]] || SOURCE=./$INPUT
  local cmd
  for cmd in gs qpdf flock; do
    command -v "$cmd" > /dev/null 2>&1 || fail "required command '$cmd' not found on PATH"
  done

  # Strip the extension only when the *basename* has one. A bare "${INPUT%.*}" cuts at
  # the last dot anywhere in the path, so "proj.v2/scan" would land in the parent as
  # "proj-compressed.pdf" instead of beside its input.
  if [[ ! -v output ]]; then
    output=$INPUT
    [[ ${INPUT##*/} != *.* ]] || output=${INPUT%.*}
    output+=-compressed.pdf
  fi
  # Checked now, not after the work. Only a file is replaced: root could replace /dev/null.
  [[ -n $output ]] || die "option '--output' requires a value"
  [[ ! -d $output && $output != */ ]] || die "output path is a directory: $output"
  [[ ! -e $output || -f $output ]] || die "output path is not a regular file: $output"
  OUTPUT=$output
  [[ $OUTPUT != - ]] || OUTPUT=./-
  if [[ -L $output ]]; then
    OUTPUT=$(readlink -f -- "$output") || die "output path is a broken link: $output"
  fi
  local output_dir
  output_dir=$(dirname -- "$OUTPUT")
  [[ -d $output_dir && -w $output_dir ]] || die "cannot write in the output's directory: $output_dir"
  [[ ! $INPUT -ef $OUTPUT ]] || die "refusing to overwrite the input file; choose a different --output"

  # target: 'any' means no cap
  local trimmed=$target
  trimmed=${trimmed#"${trimmed%%[![:space:]]*}"} # ltrim
  trimmed=${trimmed%"${trimmed##*[![:space:]]}"} # rtrim
  if [[ ${trimmed,,} != any ]]; then
    CAP=$(size_to_bytes "$trimmed") || die "invalid target size: '$target'
  expected a number with an optional unit, e.g. 2MB, 1.5mib, 512k, 2G, 800000, or 'any'
  (decimal k/m/g = 1000^n; binary ki/mi/gi = 1024^n; case-insensitive)"
    ((CAP > 0)) || die "invalid target size: '$target' (must be at least one byte)"
  fi

  max_dpi=$(integer --dpi "$max_dpi" "$DPI_MIN" "$DPI_MAX")
  QUALITY=$(integer --quality "$QUALITY" 1 100)

  # ---------- workspace + cleanup ----------
  local base=${TMPDIR:-/tmp} lock signal
  remove_abandoned "$base"
  trap 'rm -rf -- ${WORK:+"$WORK"} ${PARTIAL:+"$PARTIAL"}' EXIT
  # The signal again, so that the caller sees what ended the script; the EXIT trap runs first. With
  # no trap, bash goes on when only its child took the SIGINT.
  for signal in HUP INT TERM; do
    # shellcheck disable=SC2064  # $signal is this one's now
    trap "trap - $signal; kill -s $signal \$\$" "$signal"
  done
  WORK=$(mktemp -d -- "$base/compresspdf.XXXXXX") || fail "could not create a temp directory under $base"
  exec {lock}< "$WORK"
  flock "$lock"
  : > "$WORK/.compresspdf" # for remove_abandoned

  local insize size gray=""
  insize=$(filesize "$INPUT")
  ((GRAYSCALE == 0)) || gray=", grayscale"
  if ((CAP > 0)); then
    printf 'input:  %s (%s)\ntarget: <= %s%s\n' "$INPUT" "$(human "$insize")" "$(human "$CAP")" "$gray"
  else
    printf 'input:  %s (%s)\ntarget: any (best-effort)%s\n' "$INPUT" "$(human "$insize")" "$gray"
  fi

  # ---------- no loss at all (not with grayscale, which needs a re-encode) ----------
  # A file that is no PDF is left for Ghostscript to refuse, and one that qpdf had to repair to repair:
  # it can find more of it, and tells how many pages.
  if ((GRAYSCALE == 0)); then
    if ((insize <= CAP)) && is_pdf "$SOURCE"; then
      finish "$INPUT" "already under target, copied"
    fi
    if ! pack "$SOURCE" "$WORK/packed.pdf"; then
      rm -f -- "$WORK/packed.pdf"
    else
      # Its streams too, if that is smaller: an image loses its predictor, and can grow many times.
      if pack "$SOURCE" "$WORK/repacked.pdf" --recompress-flate --compression-level=9 &&
        (($(filesize "$WORK/repacked.pdf") < $(filesize "$WORK/packed.pdf"))); then
        mv -f -- "$WORK/repacked.pdf" "$WORK/packed.pdf"
      fi
      (($(filesize "$WORK/packed.pdf") > CAP)) || finish "$WORK/packed.pdf" "lossless"
    fi
  fi

  # ---------- written anew: text stays text ----------
  # Of an encrypted one Ghostscript can complain when nothing is wrong.
  if qpdf --is-encrypted -- "$SOURCE" > /dev/null 2>&1 &&
    qpdf --decrypt -- "$SOURCE" "$WORK/decrypted.pdf" > /dev/null 2>&1; then
    SOURCE=$WORK/decrypted.pdf
  fi
  # Of a file it cannot read -- no PDF, or one protected by a password -- Ghostscript still makes a
  # PDF, with no page, and for the second exits 0.
  local status=0 pages total
  rewrite 150 1.5 || status=$?
  pages=$(pages_read)
  if ((pages == 0)); then
    ! qpdf --requires-password -- "$SOURCE" > /dev/null 2>&1 || fail "'$INPUT' is protected by a password"
    fail_with_log "ghostscript read no page of '$INPUT': is it a PDF?"
  fi
  if ((status != 0)) || [[ ! -s $WORK/out.pdf ]]; then
    fail_with_log "compression failed (ghostscript)"
  fi

  # It repairs what it can, and leaves out the rest.
  total=$(awk '/^Processing pages 1 through [0-9]+\.$/ { print $5 + 0; exit }' < "$WORK/log")
  if [[ -n $total ]] && ((pages < total)); then
    err "warning: '$INPUT' is damaged: only $pages of its $total pages could be read"
  elif grep -qE '\*\*\*\* |^GPL Ghostscript .*[Ee]rror' "$WORK/log"; then
    err "warning: '$INPUT' may be damaged, ghostscript found errors in it: compare the result before you delete it"
  fi

  size=$(filesize "$WORK/out.pdf")
  if ((CAP == 0)); then
    local result=$WORK/out.pdf how=vector-preserving$gray
    if [[ -e $WORK/packed.pdf ]] && (($(filesize "$WORK/packed.pdf") <= size)); then
      result=$WORK/packed.pdf how=lossless
    fi
    if ((GRAYSCALE == 0 && $(filesize "$result") >= insize)); then
      result=$INPUT how="no smaller when compressed, copied"
    fi
    finish "$result" "$how"
  fi
  ((size > CAP)) || finish "$WORK/out.pdf" "vector-preserving$gray"
  keep_smallest "$WORK/out.pdf"
  [[ ! -e $WORK/packed.pdf ]] || keep_smallest "$WORK/packed.pdf"

  # ---------- the same, its images at a lower resolution ----------
  printf '  with images at 150 dpi: %s > target — lowering their resolution…\n' "$(human "$size")"
  # Up to 225: the first left the images of less as they were.
  if search rewrite 225; then
    finish "$WORK/best.pdf" "vector-preserving$gray, images at up to $DPI dpi (1-bit: $((2 * DPI)))"
  fi

  # ---------- each page an image ----------
  echo '  not enough — making the pages images…'
  for ASSEMBLER in img2pdf magick convert ""; do
    [[ -z $ASSEMBLER ]] || ! command -v "$ASSEMBLER" > /dev/null 2>&1 || break
  done
  [[ -n $ASSEMBLER ]] || fail "need img2pdf (pip install img2pdf) or ImageMagick to make the pages images"
  if search pages_as_images "$max_dpi"; then
    finish "$WORK/best.pdf" "rasterized$gray @ $DPI dpi, q$QUALITY"
  fi
  local asked=$QUALITY
  for QUALITY in 70 60 50 40; do
    if ((QUALITY < asked)) && attempt pages_as_images "$DPI_MIN"; then
      finish "$WORK/best.pdf" "rasterized$gray @ $DPI_MIN dpi, q$QUALITY"
    fi
  done

  # ---------- unreachable: the smallest there is ----------
  local smallest=$WORK/smallest.pdf
  if ((GRAYSCALE == 0 && insize <= $(filesize "$smallest"))); then
    smallest=$INPUT
  fi
  publish "$smallest"
  err "target unreachable; wrote the smallest achieved = $(human "$(filesize "$smallest")") to $OUTPUT"
  exit 1
}

# Run only when executed, not when sourced (prevents accidental runs on `source`).
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  main "$@"
fi
