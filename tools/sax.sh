#!/usr/bin/env bash
set -u

# Helpers for logging
log() { printf '%s\n' "$*" >&2; }
warn() { printf 'WARN: %s\n' "$*" >&2; }
err() { printf 'ERROR: %s\n' "$*" >&2; }

# Default variables
INPUT_TARGET=""
OUTPUT_DIR=""
AUDIO_FORMAT="mp3"
CONCATENATE=0

# Parse Flags (Supports both "--flag value" and "--flag=value")
while [[ "$#" -gt 0 ]]; do
  case $1 in
    -i | --input)
      [[ $# -ge 2 ]] || {
        err "Missing value for $1"
        exit 1
      }
      INPUT_TARGET="$2"
      shift 2
      ;;
    -i=* | --input=*)
      INPUT_TARGET="${1#*=}"
      shift 1
      ;;
    -o | --output-dir)
      [[ $# -ge 2 ]] || {
        err "Missing value for $1"
        exit 1
      }
      OUTPUT_DIR="$2"
      shift 2
      ;;
    -o=* | --output-dir=*)
      OUTPUT_DIR="${1#*=}"
      shift 1
      ;;
    -a | --audio-format)
      [[ $# -ge 2 ]] || {
        err "Missing value for $1"
        exit 1
      }
      AUDIO_FORMAT="${2,,}"
      shift 2
      ;;
    -a=* | --audio-format=*)
      AUDIO_FORMAT="${1#*=}"
      AUDIO_FORMAT="${AUDIO_FORMAT,,}"
      shift 1
      ;;
    -c | --concatenate)
      CONCATENATE=1
      shift 1
      ;;
    -h | --help)
      echo "Usage: $0 [OPTIONS]"
      echo ""
      echo "Options:"
      echo "  -i, --input=<file_or_dir>        Target presentation file or directory (Required)"
      echo "  -o, --output-dir=<dir>           Output directory for audio (Optional)"
      echo "  -a, --audio-format=<mp3|flac|wav> Output audio format (Default: mp3)"
      echo "  -c, --concatenate                Concatenate all found audio streams into a single file"
      echo "  -h, --help                       Show this help message"
      echo ""
      echo "Supported Formats: .pptx, .ppt, .ppsx, .pps, .odp"
      exit 0
      ;;
    *)
      err "Unknown parameter passed: $1"
      echo "Run '$0 --help' for usage."
      exit 1
      ;;
  esac
done

# Validation
if [[ -z "$INPUT_TARGET" ]]; then
  err "Input target is required. Use -i <file_or_dir> or --input=<file_or_dir>"
  exit 1
fi

[[ $INPUT_TARGET != -* ]] || INPUT_TARGET=./$INPUT_TARGET # find would take it for an option, such as -delete
if [[ ! -e "$INPUT_TARGET" ]]; then
  err "Input target '$INPUT_TARGET' does not exist."
  exit 1
fi

if [[ -n "$OUTPUT_DIR" ]]; then
  mkdir -p -- "$OUTPUT_DIR" || {
    err "Failed to create output directory: $OUTPUT_DIR"
    exit 1
  }
  log "Output directory set to: $OUTPUT_DIR"
fi

# Configure FFMPEG encoding arguments
case "$AUDIO_FORMAT" in
  mp3) FFMPEG_ENCODE_ARGS=(-ar 44100 -ac 2 -c:a libmp3lame -q:a 2) ;;
  flac) FFMPEG_ENCODE_ARGS=(-ar 44100 -ac 2 -c:a flac -compression_level 12) ;;
  wav) FFMPEG_ENCODE_ARGS=(-ar 44100 -ac 2 -c:a pcm_s16le) ;;
  *)
    err "Unsupported format: $AUDIO_FORMAT. Supported: mp3, flac, wav."
    exit 1
    ;;
esac

# Dependency check (ffprobe ships alongside ffmpeg; used to spot media with no audio)
for cmd in ffmpeg ffprobe unzip libreoffice; do
  if ! command -v "$cmd" &> /dev/null; then
    err "'$cmd' is not installed. Please install it first."
    exit 1
  fi
done

failures=0
partials=0
files_seen=0
MASTER_TEMP=$(mktemp -d) || {
  err "Failed to create temp directory."
  exit 1
}
# Beside the output, until they are published.
audio_temp_dir="" temp_output_audio=""
trap 'rm -rf -- "${MASTER_TEMP:?}" ${audio_temp_dir:+"$audio_temp_dir"} ${temp_output_audio:+"$temp_output_audio"}' EXIT
# ffmpeg takes a Ctrl-C and exits as if it had ended: without these, Bash goes on to the next track.
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

# free_name STEM SUFFIX: the first of STEM SUFFIX, STEM_1 SUFFIX, ... that nothing has
free_name() {
  local name=$1$2 i=0
  while [[ -e $name || -L $name ]]; do name=$1_$((++i))$2; done
  printf '%s' "$name"
}

# publish FILE_OR_DIRECTORY: gives it the name $output_target, or the next free one if another run
# took that meanwhile: a plain mv would replace its file, or go into its directory.
publish() {
  while :; do
    mv -T --no-clobber -- "$1" "$output_target"
    [[ -e $1 ]] || return 0
    [[ -e $output_target ]] || return 1
    output_target=$(free_name "$output_stem" "$output_suffix")
  done
}

log "Starting extraction process (Format: $AUDIO_FORMAT)..."
log "----------------------------------------"

# find does not follow symlinks intentionally to avoid recursive loops
if ! find "$INPUT_TARGET" -type f \( -iname "*.pptx" -o -iname "*.ppt" -o -iname "*.ppsx" -o -iname "*.pps" -o -iname "*.odp" \) -print0 > "$MASTER_TEMP/presentations"; then
  err "Part of '$INPUT_TARGET' could not be read: presentations may be missing."
  ((++failures))
fi

while IFS= read -r -d '' presentation_file; do
  ((++files_seen))

  dir=$(dirname -- "$presentation_file")
  filename=$(basename -- "$presentation_file")
  ext="${filename##*.}"

  # Keep the raw base name for LibreOffice targeting, sanitize a copy for our final output
  raw_base_name="${filename%.*}"
  base_name="${raw_base_name//[$'\r\n']/}"

  log "Processing: $filename"

  target_dir_for_audio="${OUTPUT_DIR:-$dir}"

  if ((CONCATENATE == 1)); then
    output_stem=$target_dir_for_audio/$base_name output_suffix=.$AUDIO_FORMAT
  else
    output_stem=$target_dir_for_audio/${base_name}_audios output_suffix=""
  fi
  output_target=$(free_name "$output_stem" "$output_suffix")
  [[ $output_target == "$output_stem$output_suffix" ]] ||
    log "  Name collision detected. Output renamed to: $(basename -- "$output_target")"

  # Per-file work directory uses mktemp to avoid embedding filename
  # characters into paths (matters for LibreOffice's file:// URL).
  if ! temp_dir=$(mktemp -d "$MASTER_TEMP/work.XXXXXX"); then
    err "Failed to create work directory for '$filename'. Skipping."
    ((++failures))
    continue
  fi

  target_pptx="$presentation_file"

  # Legacy binary formats (.ppt and .pps) must be converted first
  if [[ "${ext,,}" == "ppt" || "${ext,,}" == "pps" ]]; then
    log "  Converting legacy format to temporary .pptx..."
    if ! libreoffice --headless \
      -env:UserInstallation="file://$temp_dir/lo_profile" \
      --convert-to pptx --outdir "$temp_dir" "$presentation_file" \
      > "$temp_dir/lo.log" 2>&1; then

      warn "LibreOffice convert failed for '$filename'. Skipping."
      cat "$temp_dir/lo.log" >&2
      ((++failures))
      rm -rf -- "$temp_dir"
      continue
    fi

    # LibreOffice outputs using the RAW filename, so we must search for that
    target_pptx="$temp_dir/$raw_base_name.pptx"
    if [[ ! -f "$target_pptx" ]]; then
      warn "LibreOffice exited 0 but target file was not created for '$filename'. Skipping."
      ((++failures))
      rm -rf -- "$temp_dir"
      continue
    fi
  fi

  # Extraction (Works natively for .pptx, .ppsx, and .odp)
  unzip_status=0
  # By a link of a plain name: unzip takes a `[` in the archive's own for a pattern.
  ln -s -- "$(realpath -- "$target_pptx")" "$temp_dir/deck"
  (cd -- "$temp_dir" && unzip -q deck -d unzipped > unzip.log 2>&1) || unzip_status=$?
  if ((unzip_status == 1)); then # unzip's warnings: everything was extracted
    unzip_status=0
    warn "Minor archive errors detected during unzip of '$filename'."
  elif ((unzip_status != 0)); then
    warn "'$filename' is damaged; some of it could not be extracted:"
    cat "$temp_dir/unzip.log" >&2
  fi

  # Search the ENTIRE unzipped directory.
  if [[ -d "$temp_dir/unzipped" ]]; then

    mapfile -d '' audio_files < <(
      find "$temp_dir/unzipped" -type f \( \
        -iname '*.m4a' -o -iname '*.wav' -o -iname '*.wma' -o \
        -iname '*.mp3' -o -iname '*.aac' -o -iname '*.ogg' -o \
        -iname '*.flac' -o -iname '*.mp4' \
        \) -print0 | sort -zV
    )

    if ((${#audio_files[@]} > 0)); then
      list_file="$temp_dir/list.txt"

      if ((CONCATENATE == 1)); then
        audio_temp_dir="$temp_dir/audio_streams"
      else
        # Beside its place, under a name that nothing has, and with a new
        # directory's mode: mktemp's is 700.
        audio_temp_dir=$(mktemp -d -- "${output_target}.XXXXXX")
        chmod "$(printf %o $((0777 & ~$(umask))))" -- "$audio_temp_dir"
      fi

      if [[ -z $audio_temp_dir ]] || ! mkdir -p -- "$audio_temp_dir"; then
        err "Failed to create a working directory for: $output_target"
        ((++failures))
        rm -rf -- "$temp_dir"
        continue
      fi

      tracks_ok=0
      tracks_failed=0
      i=0

      log "  Normalizing ${#audio_files[@]} audio stream(s)..."

      for audio in "${audio_files[@]}"; do
        ((++i))

        # A muted video is ordinary in a deck, not an error, so skip media that
        # carries no audio stream. Only skip when ffprobe read the file cleanly and
        # found nothing; if ffprobe itself chokes, fall through and let ffmpeg
        # report the real problem rather than silently swallowing a corrupt file.
        probe_streams=$(ffprobe -v error -select_streams a \
          -show_entries stream=codec_type -of csv=p=0 -i "$audio" 2> /dev/null)
        probe_rc=$?
        if ((probe_rc == 0)) && [[ -z "$probe_streams" ]]; then
          log "  Skipping '$(basename -- "$audio")': no audio stream."
          continue
        fi

        # If concatenating, use WAV intermediates to prevent VLC duration bugs.
        # If not concatenating, encode directly to final target format.
        if ((CONCATENATE == 1)); then
          dest_audio=$(printf '%s/%04d.wav' "$audio_temp_dir" "$i")
          TRACK_ARGS=(-ar 44100 -ac 2 -c:a pcm_s16le)
        else
          dest_audio=$(printf '%s/%04d.%s' "$audio_temp_dir" "$i" "$AUDIO_FORMAT")
          TRACK_ARGS=("${FFMPEG_ENCODE_ARGS[@]}")
        fi

        # One bad track must not cost us the good ones. Drop whatever ffmpeg left
        # behind (a truncated or empty file would otherwise get published) and
        # carry on with the rest of the presentation.
        if ! ffmpeg -nostdin -i "$audio" "${TRACK_ARGS[@]}" \
          -y "$dest_audio" -hide_banner -loglevel error 2> "$temp_dir/err_${i}.log"; then
          warn "Transcode failed for '$(basename -- "$audio")' in '$filename'. Skipping this track."
          cat "$temp_dir/err_${i}.log" >&2
          rm -f -- "$dest_audio"
          ((++tracks_failed))
          continue
        fi

        ((++tracks_ok))

        if ((CONCATENATE == 1)); then
          printf "file '%s'\n" "$dest_audio" >> "$list_file"
        fi
      done

      if ((tracks_ok > 0)); then
        if ((tracks_failed > 0)); then
          warn "  ${tracks_failed} of $((tracks_ok + tracks_failed)) track(s) failed in '$filename'; keeping the other ${tracks_ok}."
        fi
        if ((tracks_failed > 0 || unzip_status != 0)); then
          ((++partials))
        fi

        if ((CONCATENATE == 1)); then
          log "  Concatenating audio to: $output_target"

          # Beside its place, as the directory below: a copy can fail half-way.
          temp_output_audio=$(mktemp --suffix=".$AUDIO_FORMAT" -- "$output_target.XXXXXX") || {
            err "Failed to create a file beside: $output_target"
            ((++failures))
            rm -rf -- "$temp_dir"
            continue
          }

          # Encode the pristine WAV files into the final lossy/lossless target container
          if ! ffmpeg -nostdin -f concat -safe 0 -i "$list_file" "${FFMPEG_ENCODE_ARGS[@]}" -y "$temp_output_audio" \
            -hide_banner -loglevel error 2> "$temp_dir/concat_err.log"; then
            warn "Concatenation failed for '$filename'."
            cat "$temp_dir/concat_err.log" >&2
            rm -f -- "$temp_output_audio"
            ((++failures))
          else
            chmod "$(printf %o $((0666 & ~$(umask))))" -- "$temp_output_audio"
            if publish "$temp_output_audio"; then
              log "  ✓ Success."
            else
              ((++failures))
            fi
          fi
        else
          # Atomic publish for per-track directories
          if publish "$audio_temp_dir"; then
            log "  ✓ Success. Audio files saved to: $output_target"
          else
            ((++failures))
          fi
        fi
      else
        # Nothing usable came out of this presentation: every track either failed
        # or carried no audio. Only the former is an error.
        if ((tracks_failed > 0 || unzip_status != 0)); then
          warn "No audio track of '$filename' could be read. Skipping presentation."
          ((++failures))
        else
          log "  Skipping: media found, but none of it carries an audio stream."
        fi

        if ((CONCATENATE == 0)); then
          rm -rf -- "${audio_temp_dir:?}"
        fi
      fi

    else
      if ((unzip_status != 0)); then
        warn "Unzip failed entirely; no media could be extracted."
        ((++failures))
      else
        log "  Skipping: No recognized audio formats found."
      fi
    fi
  else
    warn "Unzip produced no output for '$filename'. Skipping."
    ((++failures))
  fi

  rm -rf -- "$temp_dir"
done < "$MASTER_TEMP/presentations"

log "----------------------------------------"

# Guard against processing empty directories or typos
if ((files_seen == 0)); then
  warn "No presentation files found in '$INPUT_TARGET'."
  exit 1
fi

# A presentation that yielded *some* audio is a partial success, not a failure: the good
# tracks are on disk and the warnings above name what was dropped. Only a presentation
# that produced nothing usable counts against the exit code. To make partials fail the
# run instead, fold `partials` into the `failures > 0` test below.
if ((failures > 0)); then
  err "Completed with $failures failure(s). Check the logs above."
  exit 1
elif ((partials > 0)); then
  warn "All done, with $partials partial extraction(s). Check the logs above."
  exit 0
else
  log "All done! Zero failures."
  exit 0
fi
