#!/usr/bin/env bash
# sax.sh -- extract the audio of presentations, in the order of their slides. See --help for usage,
# docs/tools.md for why it works as it does.
#
# No errexit: a presentation that fails, or a track, is counted, and the others go on. So what can
# fail is checked where it is called.
set -uo pipefail

PROG=${0##*/}
INPUT=""      # presentation, or directory of them
OUTPUT_DIR="" # empty: beside each presentation
FORMAT=mp3
CONCATENATE=0
ENCODER=() # ffmpeg's options for $FORMAT

WORKSPACE=""   # removed at exit
UNPUBLISHED="" # the output until it has its name; removed at exit

# Of the presentation at hand
WORK=""           # its own directory in the workspace, with it as `deck`
declare -A PARTS  # the names of what it holds
declare -A FOLDED # those in lower case -> the names
declare -A TAKEN  # the parts that MEDIA has
declare -A SAID   # the warnings that it has had
MEDIA=()          # paths of what can have audio, in order
DOUBTS=0          # whether something of it may be missing

usage() {
  cat << END_USAGE
$PROG — extract the audio of presentations, in the order of their slides

Usage: $PROG -i FILE_OR_DIR [options]

Options:
  -i, --input PATH          a presentation, or a directory to search with those below it (required)
  -o, --output-dir DIR      where the audio goes (default: beside each presentation)
  -a, --audio-format FMT    mp3, flac or wav (default: mp3)
  -c, --concatenate         join the tracks of a presentation into one file
  -h, --help                show this help

  A value can follow its option after an '=' too.

It reads .pptx, .pptm, .ppsx, .ppsm, .ppt, .pps and .odp, and videos in them for their sound. The
tracks of TALK.pptx go to TALK_audios/0001.mp3 and on, or with -c to TALK.mp3; nothing is
overwritten: a name that is taken gets a _1. The tracks of a .ppt or .pps are in the order of its
list of sounds, which need not be the slides'. Audio that a slide only links to is not
extracted, which is said.

Exit status: 0 if each presentation was read, even if some of its audio was lost, which is said;
1 if one failed, there was none, or part of the directory could not be read; 2 for a mistake in the
options.
END_USAGE
}

log() { printf '%s\n' "$*" >&2; }
warn() { printf '%s: warning: %s\n' "$PROG" "$*" >&2; }
# warn_once MESSAGE: of a presentation; a slide has a link to its media twice
warn_once() {
  [[ ${SAID[$1]+set} ]] || warn "$1"
  SAID[$1]=1
}
# doubt MESSAGE: the same, of what may be missing
doubt() {
  DOUBTS=1
  warn_once "$1"
}
err() { printf '%s: %s\n' "$PROG" "$*" >&2; }
die() {
  err "$*"
  echo "Try '$PROG --help' for usage." >&2
  exit 2
} # usage error
fail() {
  err "$*"
  exit 1
}

# rsync-backup's: `-i -c` is a forgotten value, not a file named "-c".
need_value() { # need_value FLAG VALUE-OR-EMPTY
  [[ -n $2 ]] || die "option '$1' requires a value"
  [[ $2 != -* ]] || die "option '$1' was given '$2', which looks like another option (a value like that goes after the long option and '=')"
}

parse_args() {
  while (($# > 0)); do
    case $1 in
      -i | --input | -o | --output-dir | -a | --audio-format)
        need_value "$1" "${2-}"
        set_option "$1" "$2"
        shift 2
        ;;
      -i=* | --input=* | -o=* | --output-dir=* | -a=* | --audio-format=*)
        [[ -n ${1#*=} ]] || die "option '${1%%=*}' requires a value"
        set_option "${1%%=*}" "${1#*=}"
        shift
        ;;
      -c | --concatenate)
        CONCATENATE=1
        shift
        ;;
      -h | --help)
        usage
        exit 0
        ;;
      *) die "unknown argument: $1" ;;
    esac
  done
}

set_option() {
  case $1 in
    -i | --input) INPUT=$2 ;;
    -o | --output-dir) OUTPUT_DIR=$2 ;;
    *) FORMAT=${2,,} ;;
  esac
}

discard() { [[ -z $1 ]] || rm -rf -- "${1:?}"; } # discard PATH-OR-EMPTY

# free_name STEM SUFFIX: the first of STEM SUFFIX, STEM_1 SUFFIX, ... that nothing has
free_name() {
  local name=$1$2 i=0
  while [[ -e $name || -L $name ]]; do name=$1_$((++i))$2; done
  printf '%s' "$name"
}

# publish STEM SUFFIX: gives $UNPUBLISHED the first name that is free, and prints it. A plain mv would
# replace the file, or go into the directory, of another run that took the name meanwhile.
publish() {
  local name
  while :; do
    name=$(free_name "$1" "$2")
    mv -T --no-clobber -- "$UNPUBLISHED" "$name"
    [[ -e $UNPUBLISHED ]] || break
    [[ -e $name ]] || return 1
  done
  printf '%s' "$name"
}

# ---------- what a presentation holds ----------

# find_part NAME: sets PART to the name of that part, or to that of one that differs in case, which for
# OOXML is the same. Fails if there is none.
find_part() {
  local key=${1,,}
  PART=""
  if [[ -z $1 ]]; then
    return 1
  elif [[ ${PARTS[$1]+set} ]]; then
    PART=$1
  else
    PART=${FOLDED[$key]-}
  fi
  [[ -n $PART ]]
}

# resolve PART REFERENCE: sets NAME to the name of what a part refers to
resolve() {
  local base=""
  [[ $1 != */* ]] || base=${1%/*}
  [[ $2 != /* ]] || base=""
  NAME=$(realpath -sm -- "/$base/$2")
  NAME=${NAME#/}
}

# take PART REFERENCE: adds to MEDIA, once, what a part refers to: by the name as it is written, as
# LibreOffice does, or without the percent-encoding of a URL. Fails if it is not there.
take() {
  local decoded=${2//\\/\\\\}
  resolve "$1" "$2"
  if ! find_part "$NAME"; then
    printf -v decoded '%b' "${decoded//%/\\x}" 2> /dev/null
    resolve "$1" "$decoded"
    find_part "$NAME" || return 1
  fi
  [[ ! ${TAKEN[$PART]+set} ]] || return 0
  TAKEN[$PART]=1
  MEDIA+=("$WORK/unpacked/$PART")
}

# query PART OPTION...: reads into LINES what xmlstarlet selects of it. Fails if it is no XML.
query() {
  local status=0
  xmlstarlet sel "${@:2}" "$WORK/unpacked/$1" > "$WORK/selected" 2>> "$WORK/log" || status=$?
  mapfile -t LINES < "$WORK/selected"
  ((status <= 1)) # 1: nothing selected
}

# relationships PART: reads into LINES the ID|TYPE|MODE|TARGET of each relationship of an OOXML part;
# it can have none. Elements are matched without their namespace, which is another in the format's
# Strict variant.
relationships() {
  local dir=""
  [[ $1 != */* ]] || dir=${1%/*}/
  LINES=()
  find_part "${dir}_rels/${1##*/}.rels" || return 0
  query "$PART" -T -t -m "//*[local-name()='Relationship']" \
    -v @Id -o '|' -v @Type -o '|' -v @TargetMode -o '|' -v @Target -n
}

# references PART XPATH: reads into LINES the relationship IDs of an OOXML part, in the order of its XML
references() { query "$1" -T -t -m "$2/@*[contains(namespace-uri(), '/relationships')]" -v . -n; }

# read_ooxml: takes the media of a .pptx, slide by slide (ECMA-376: the order of the slides is
# sldIdLst's, and a part's name says nothing of it). Fails if its main part is not there or no XML.
read_ooxml() {
  local line id type mode target main=""
  local -A slides=()
  relationships "" || return 1
  for line in "${LINES[@]}"; do
    IFS='|' read -r id type mode target <<< "$line"
    [[ ${type##*/} != officeDocument ]] || main=$target
  done
  resolve "" "$main"
  find_part "$NAME" || return 1
  main=$PART
  relationships "$main" || return 1
  for line in "${LINES[@]}"; do
    IFS='|' read -r id type mode target <<< "$line"
    [[ -n $id && ${type##*/} == slide ]] || continue
    resolve "$main" "$target"
    slides[$id]=$NAME
  done
  references "$main" "//*[local-name()='sldId']" || return 1
  local ids=("${LINES[@]}")
  for id in "${ids[@]}"; do
    if ! find_part "${slides[${id:-none}]-}" || ! read_slide "$PART"; then
      doubt "one of its slides cannot be read"
    fi
  done
}

# read_slide PART: takes its media. Fails if it is no XML.
read_slide() {
  local line id type mode target
  local -A targets=()
  relationships "$1" || return 1
  for line in "${LINES[@]}"; do
    IFS='|' read -r id type mode target <<< "$line"
    [[ -z $id ]] || targets[$id]="" # known; of an image, nothing is to be taken
    case ${type##*/} in
      audio | video | media) ;;
      *) continue ;;
    esac
    if [[ $mode != External ]]; then
      if [[ -n $id ]]; then targets[$id]=$target; else doubt "one of its slides has a sound or film with no Id"; fi
    elif [[ $target != NULL ]]; then
      warn_once "it only links to $target: not extracted"
    fi
  done
  references "$1" "//*" || return 1
  for id in "${LINES[@]}"; do
    [[ -n $id ]] || continue # PowerPoint writes empty ones
    [[ ${targets[$id]+set} ]] || doubt "one of its slides refers to '$id', which it does not define"
    target=${targets[$id]-}
    [[ -z $target ]] || take "$1" "$target" || doubt "it refers to '$target', which is not in it"
  done
}

# read_odf: takes the media of an .odp, page by page. A page's transition sound is in its style.
# Fails if it is no XML.
read_odf() {
  local ns=urn:oasis:names:tc:opendocument:xmlns href
  query content.xml -N draw=$ns:drawing:1.0 -N style=$ns:style:1.0 -N presentation=$ns:presentation:1.0 \
    -N anim=$ns:animation:1.0 -N xlink=http://www.w3.org/1999/xlink -T -t -m //draw:page \
    -m '//style:style[@style:name = current()/@draw:style-name]//presentation:sound' -v @xlink:href -n -b \
    -m './/draw:plugin | .//presentation:sound | .//anim:audio' -v @xlink:href -n || return 1
  for href in "${LINES[@]}"; do
    href=${href#vnd.sun.star.Package:} # LibreOffice's
    [[ -n $href ]] || continue
    if [[ $href != @(/|../)* ]] && take "" "$href"; then
      continue
    elif [[ $href =~ ^([a-zA-Z][a-zA-Z0-9+.-]*:|/|\.\./) ]]; then
      warn_once "it only links to $href: not extracted"
    else
      doubt "it refers to '$href', which is not in it"
    fi
  done
}

# read_zip: takes the media of a .pptx or an .odp
read_zip() {
  local name key read_order=read_ooxml
  # In the workspace: 7-Zip replaces a * in its -o with the archive's name. -aou: keeps both of two
  # members of one name.
  if ! (cd -- "$WORK" && 7zz x -tzip -aou -bso0 -bsp0 -ounpacked -- deck) > "$WORK/log" 2>&1 < /dev/null; then
    doubt "7-Zip did not extract all of it. Taking what is there:"
    cat -- "$WORK/log" >&2
  fi
  [[ -d $WORK/unpacked ]] || return 1
  chmod -R u+rwX -- "$WORK/unpacked"
  # Only files: a link could lead out of it.
  while IFS= read -r -d '' name; do
    key=${name,,}
    PARTS[$name]=1 FOLDED[$key]=$name
  done < <(find "$WORK/unpacked" -type f -printf '%P\0')

  if find_part META-INF/manifest.xml && [[ $(< "$WORK/unpacked/$PART") == *encryption-data* ]]; then
    err "it is protected by a password"
    return 1
  fi
  ! find_part content.xml || read_order=read_odf
  $read_order || doubt "its slides cannot be read: what it holds is taken by name"

  # What no slide refers to: a layout's sound, or all if the slides cannot be read.
  while IFS= read -r -d '' name; do
    case ${name,,} in
      *.aac | *.ac3 | *.aif | *.aifc | *.aiff | *.amr | *.au | *.flac | *.m4a | *.m4b | *.mka | *.mp2 | *.mp3 | *.oga | *.ogg | *.opus | *.snd | *.wav | *.wma) ;;
      *.3g2 | *.3gp | *.asf | *.avi | *.flv | *.m2ts | *.m4v | *.mkv | *.mov | *.mp4 | *.mpe | *.mpeg | *.mpg | *.mts | *.ogv | *.qt | *.ts | *.vob | *.webm | *.wmv) ;;
      *) continue ;;
    esac
    take "" "$name"
  done < <(printf '%s\0' "${!PARTS[@]}" | sort -zV)
  ((DOUBTS == 0 || ${#MEDIA[@]} > 0))
}

# ---------- .ppt and .pps: [MS-PPT] ----------

# integers FILE OFFSET COUNT: reads into WORDS that many numbers of 32 bits. Fails at the file's end.
integers() {
  mapfile -t WORDS < <(od -An -v -w4 -tu4 --endian=little -j "$2" -N "$((4 * $3))" -- "$1" 2>> "$WORK/log")
  ((${#WORDS[@]} == $3))
}

# records START END: reads into RECORDS "TYPE BODY LENGTH" of each record there (2.3.1). Fails if they
# do not fit, with the last one cut, or are 5000: each costs a process, and a damaged file can seem to
# have millions.
records() {
  local at=$1 length
  RECORDS=()
  while ((at + 8 <= $2)); do
    ((${#RECORDS[@]} < 5000)) && integers "$WORK/document" "$at" 2 || return 1
    ((at += 8, length = WORDS[1] > $2 - at ? $2 - at : WORDS[1]))
    RECORDS+=("$((WORDS[0] >> 16)) $at $length")
    ((length == WORDS[1])) || return 1
    ((at += length))
  done
}

# find_document: sets AT to the offset of the document in its stream, by the steps of 2.1.2: a file
# that was saved in part holds older ones too, and the newest is not always the last.
find_document() {
  local edit older document="" id count i edits=0
  integers "$WORK/user" 0 5 || return 1
  edit=${WORDS[4]}
  while ((edit > 0)); do
    integers "$WORK/document" "$edit" 7 && ((WORDS[0] >> 16 == 4085)) || return 1 # RT_UserEditAtom
    older=${WORDS[4]}
    : "${document:=${WORDS[6]}}"
    AT=${WORDS[5]}
    integers "$WORK/document" "$AT" 2 && ((WORDS[0] >> 16 == 6002)) || return 1 # RT_PersistDirectoryAtom
    integers "$WORK/document" "$((AT + 8))" "$((WORDS[1] / 4))" || return 1
    for ((i = 0; i < ${#WORDS[@]}; i += count + 1)); do
      ((id = WORDS[i] & 0xFFFFF, count = WORDS[i] >> 20))
      if ((document >= id && document < id + count)); then
        AT=${WORDS[i + 1 + document - id]-}
        [[ -n $AT ]]
        return
      fi
    done
    ((older < edit && ++edits < 1000)) || return 1 # a damaged file can have a circle of them
    edit=$older
  done
  return 1
}

# read_ppt: takes the sounds of a .ppt, which are whole WAV or AIFF files (2.4.16.3)
read_ppt() {
  local storage record atom type body length end size found children sounds=() links=0
  # A file for PowerPoint 95 too has the document of that one at its root.
  for storage in PP97_DUALSTORAGE/ ""; do
    gsf cat "$WORK/deck" "${storage}Current User" > "$WORK/user" 2> "$WORK/log" &&
      gsf cat "$WORK/deck" "${storage}PowerPoint Document" > "$WORK/document" 2>> "$WORK/log" && break
  done || {
    cat -- "$WORK/log" >&2
    return 1
  }
  if integers "$WORK/user" 12 1 && ((WORDS[0] == 0xF3D1C4DF)); then
    err "it is protected by a password"
    return 1
  fi
  if ! find_document || ! integers "$WORK/document" "$AT" 2 || ((WORDS[0] >> 16 != 1000)); then # RT_Document
    err "it is damaged, or older than PowerPoint 97"
    return 1
  fi
  size=$(stat -c %s "$WORK/document")
  ((end = AT + 8 + WORDS[1]))
  if ((end > size)); then
    end=$size
    doubt "it is cut short"
  fi
  records "$((AT + 8))" "$end" || doubt "it is damaged"
  children=("${RECORDS[@]}")
  for record in "${children[@]}"; do
    read -r type body length <<< "$record"
    case $type in
      1033) # RT_ExternalObjectList
        records "$body" "$((body + length))" || doubt "its list of links is damaged"
        for atom in "${RECORDS[@]}"; do
          case ${atom%% *} in
            4102 | 4103 | 4109 | 4110 | 4112) ((++links)) ;; # RT_External: AviMovie MciMovie MidiAudio CdAudio WavAudioLink
          esac
        done
        ;;
      2020) # RT_SoundCollection
        records "$body" "$((body + length))" || doubt "its list of sounds is damaged"
        sounds+=("${RECORDS[@]}")
        ;;
    esac
  done
  for record in "${sounds[@]}"; do
    read -r type body length <<< "$record"
    ((type == 2022)) || continue # RT_Sound
    records "$body" "$((body + length))" || doubt "one of its sounds is damaged"
    found=${#MEDIA[@]}
    for atom in "${RECORDS[@]}"; do
      read -r type body length <<< "$atom"
      ((type == 2023)) || continue # RT_SoundDataBlob
      MEDIA+=("$WORK/sound $((${#MEDIA[@]} + 1))")
      dd if="$WORK/document" of="${MEDIA[-1]}" iflag=skip_bytes,count_bytes skip="$body" count="$length" \
        bs=1M status=none || return 1
    done
    ((${#MEDIA[@]} > found)) || doubt "one of its sounds has no data"
  done
  ((links == 0)) || warn "it only links to $links sound(s) or film(s): not extracted"
  ((DOUBTS == 0 || ${#MEDIA[@]} > 0))
}

# ---------- its audio ----------

# run_ffmpeg OPTION... OUTPUT: fails if it does. Shows and keeps in COMPLAINT what it says is wrong: it
# goes on past a damaged part, and exits 0.
run_ffmpeg() {
  local status=0
  # Not in a $( ), whose shell would take a signal in this one's place.
  ffmpeg -nostdin -hide_banner -loglevel error "${@:1:$#-1}" -y "file:${*: -1}" 2> "$WORK/log" || status=1
  echo >> "$WORK/log" || status=1 # a full disk would hide what it said
  COMPLAINT=$(< "$WORK/log")
  [[ -z $COMPLAINT ]] || printf '%s\n' "$COMPLAINT" >&2
  ((status == 0)) && [[ -z $COMPLAINT ]] || DOUBTS=1
  return "$status"
}

# make_tracks DIR EXTENSION OPTION...: writes the audio of each of MEDIA there, as 0001.EXTENSION and
# on, and sets TRACKS to their number and LOST to that of those that failed. Fails if the disk is full.
make_tracks() {
  local dir=$1 extension=$2 media track streams
  shift 2
  TRACKS=0 LOST=0
  for media in "${MEDIA[@]}"; do
    printf -v track '%04d.%s' "$((TRACKS + 1))" "$extension"
    # What ffprobe cannot read is left for ffmpeg to complain of.
    if streams=$(ffprobe -v error -select_streams a -show_entries stream=index -of csv=p=0 \
      -i "file:$media" 2> /dev/null); then
      if [[ -z $streams ]]; then # a muted video, which is ordinary
        log "  Skipping '${media##*/}': no audio stream."
        continue
      fi
      mapfile -t LINES <<< "$streams"
      ((${#LINES[@]} == 1)) || warn "'${media##*/}' has ${#LINES[@]} audio streams: only the one that ffmpeg prefers is taken"
    fi
    if run_ffmpeg -i "file:$media" -vn -abort_on empty_output "$@" "$dir/$track"; then
      ((++TRACKS))
      printf "file '%s'\n" "$track" >> "$WORK/tracks" || return 1
      [[ -z $COMPLAINT ]] || warn "ffmpeg complains of '${media##*/}': compare $track with it"
    elif ! head -c 100000 /dev/zero > "$dir/room"; then
      return 1
    else
      warn "no track could be made of '${media##*/}'"
      rm -f -- "${dir:?}/${track:?}" "${dir:?}/room"
      ((++LOST))
    fi
  done
}

# extract FILE: writes the audio of a presentation. Fails if there is some, or can be, and none could
# be had.
extract() {
  local path=$1 name=${1##*/} stem suffix="" target=${OUTPUT_DIR:-${1%/*}}/ made reader=read_zip
  [[ $1 == /* ]] || path=$PWD/$1
  ln -s -- "$path" "$WORK/deck" || return 1 # a plain name, for 7-Zip and gsf
  # By what it is, not what it is called. Else a zip, with whatever ahead of it.
  if integers "$WORK/deck" 0 2 && ((WORDS[0] == 0xE011CFD0 && WORDS[1] == 0xE11AB1A1)); then
    reader=read_ppt
    if [[ $(gsf list "$WORK/deck" 2> /dev/null) == *EncryptedPackage* ]]; then # of a .pptx: [MS-OFFCRYPTO]
      err "it is protected by a password"
      return 1
    fi
  fi
  if ! $reader; then
    err "'$name' could not be read"
    return 1
  fi
  if ((${#MEDIA[@]} == 0)); then
    log "  Skipping: no audio in it."
    return 0
  fi
  log "  ${#MEDIA[@]} audio or video file(s)..."

  stem=$target${name%.*}
  # Beside its place: from the workspace, on another file system, it would be a copy, which can fail
  # half-way.
  if ((CONCATENATE)); then
    mkdir "$WORK/tracks.d" || return 1
    # As WAV: of joined MP3s, VLC gets the duration wrong. All alike, as the demuxer needs.
    make_tracks "$WORK/tracks.d" wav -ar 44100 -ac 2 -c:a pcm_s16le -rf64 auto || return 1
    suffix=.$FORMAT
    UNPUBLISHED=$(mktemp --suffix="$suffix" -- "$target.sax.XXXXXX") || return 1
    chmod "$(printf %o "$((0666 & ~$(umask)))")" -- "$UNPUBLISHED"
  else
    UNPUBLISHED=$(mktemp -d -- "$target.sax.XXXXXX") || return 1
    chmod "$(printf %o "$((0777 & ~$(umask)))")" -- "$UNPUBLISHED"
    make_tracks "$UNPUBLISHED" "$FORMAT" "${ENCODER[@]}" || return 1
    stem+=_audios
  fi
  if ((TRACKS == 0)); then
    if ((DOUBTS)); then
      err "no audio of '$name' could be read"
      return 1
    fi
    log "  Skipping: none of it has an audio stream."
    return 0
  fi
  if ((CONCATENATE)); then
    mv -- "$WORK/tracks" "$WORK/tracks.d/list" || return 1
    run_ffmpeg -f concat -i "file:$WORK/tracks.d/list" "${ENCODER[@]}" "$UNPUBLISHED" || return 1
  fi
  made=$(publish "$stem" "$suffix") || {
    err "could not write '$stem$suffix'"
    return 1
  }
  UNPUBLISHED=""
  ((LOST == 0)) || warn "$LOST of $((TRACKS + LOST)) tracks of '$name' are lost"
  printf '  → %s (%s track(s))\n' "$made" "$TRACKS"
}

# find_presentations: writes them to $WORKSPACE/presentations, each ended by a NUL. Fails if part of
# the directory cannot be read.
find_presentations() {
  if [[ ! -d $INPUT ]]; then
    printf '%s\0' "$INPUT" > "$WORKSPACE/presentations"
    return
  fi
  # -xtype: links to files too, but not to directories, which can go round. ~$ is PowerPoint's mark
  # that a file is open, ._ what macOS keeps of one on other file systems.
  local status=0
  find -H "$INPUT" -xtype f ! -name '~$*' ! -name '._*' \
    -regextype posix-extended -iregex '.*\.(pptx|pptm|ppsx|ppsm|ppt|pps|odp)' -print0 > "$WORKSPACE/found" || status=1
  sort -z -- "$WORKSPACE/found" > "$WORKSPACE/presentations" || status=1
  return "$status"
}

main() {
  parse_args "$@"
  [[ -n $INPUT ]] || die "no input given: -i FILE_OR_DIR"
  [[ $INPUT == */* ]] || INPUT=./$INPUT # -delete would be an option to find
  [[ -e $INPUT ]] || die "input not found: $INPUT"
  case $FORMAT in
    mp3) ENCODER=(-c:a libmp3lame -q:a 2) ;;
    # Without a block size ffmpeg takes that of the first piece it decodes: a file cut from another can
    # begin with a very short one, which fails, or makes a larger file. 4096 is flac's own.
    flac) ENCODER=(-c:a flac -compression_level 12 -frame_size 4096) ;;
    wav) ENCODER=(-c:a pcm_s16le -rf64 auto) ;; # past 4 GiB
    *) die "unknown audio format: $FORMAT (mp3, flac or wav)" ;;
  esac
  local cmd
  for cmd in ffmpeg ffprobe 7zz gsf xmlstarlet; do
    command -v "$cmd" > /dev/null 2>&1 || fail "required command '$cmd' not found on PATH"
  done
  if [[ -n $OUTPUT_DIR ]]; then
    mkdir -p -- "$OUTPUT_DIR" && [[ -w $OUTPUT_DIR ]] || die "cannot write in the output directory: $OUTPUT_DIR"
  fi

  local signal
  trap 'discard "$WORKSPACE"; discard "$UNPUBLISHED"' EXIT
  # The signal again, so that the caller sees what ended the script; the EXIT trap runs first. With
  # no trap, bash goes on to the next track when only its child took the SIGINT.
  for signal in HUP INT TERM; do
    # shellcheck disable=SC2064  # $signal is this one's now
    trap "trap - $signal; kill -s $signal \$\$" "$signal"
  done
  WORKSPACE=$(mktemp -d) || fail "could not create a temporary directory"
  [[ $WORKSPACE == /* ]] || WORKSPACE=$PWD/$WORKSPACE # a relative TMPDIR

  local presentation seen=0 failed=0 partial=0
  if ! find_presentations; then
    err "part of '$INPUT' could not be read: presentations may be missing"
    ((++failed))
  fi
  while IFS= read -r -d '' presentation; do
    log "$presentation"
    ((++seen))
    PARTS=() FOLDED=() TAKEN=() SAID=() MEDIA=() DOUBTS=0
    WORK=$WORKSPACE/work
    if ! mkdir -- "$WORK" || ! extract "$presentation"; then
      ((++failed))
    elif ((DOUBTS)); then
      ((++partial))
    fi
    discard "$WORK"
    discard "$UNPUBLISHED"
    UNPUBLISHED=""
  done < "$WORKSPACE/presentations"

  ((seen > 0)) || fail "no presentation in '$INPUT'"
  ((partial == 0)) || warn "of $partial presentation(s) some audio may be missing: see above"
  ((failed == 0)) || fail "$failed failure(s): see above"
}

main "$@"
