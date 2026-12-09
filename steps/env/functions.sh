## functions

function fail {
    echo $@ 1>&2
    false
}

export -f fail

function __download {
    local src=$1
    local dst=$2
    if [ -n "$DOWNLOAD_SRC_URL" ]; then
        src="$DOWNLOAD_SRC_URL"
    fi
    if [ -z "$src" ]; then
        fail "No URL to download from"
    fi
    # If dst is unset or a directory, infers dst pathname from src
    if [ -z "$dst" -o "${dst: -1}" == "/" ]; then
        dst="$dst${src##*/}"
        dst="${dst%%\?*}"
    fi
    local dstdir=${dst%/*}
    if [ -n "$dstdir" -a "$dstdir" != "$dst" ]; then
        mkdir -p $dstdir
    fi
    echo -n "Downloading: $src..."
    # Put cURL first because it accept URIs (like file://...)
    if which curl >/dev/null; then
        echo " (cURL)"
        curl -S --fail -# -L --retry 999 --retry-max-time 0 "$src" -o "$dst" 2>&1
    elif which wget >/dev/null; then
        echo " (wget)"
        wget --retry-connrefused --progress=bar:force "$src" -O "$dst" 2>&1
    elif which python >/dev/null; then
        echo " (python)"
        python -c <<EOF
import sys
import time
if sys.version_info >= (3,):
    import urllib.request as urllib
else:
    import urllib


def reporthook(count, block_size, total_size):
    global start_time
    if count == 0:
        start_time = time.time()
        return
    duration = time.time() - start_time
    progress_size = float(count * block_size)
    if duration != 0:
        if total_size == -1:
            total_size = block_size
            percent = 'Unknown size, '
        else:
            percent = '%.0f%%, ' % float(count * block_size * 100 / total_size)
        speed = int(progress_size / (1024 * duration))
        sys.stdout.write('\r%s%.2f MB, %d KB/s, %d seconds passed'
                         % (percent, progress_size / (1024 * 1024), speed, duration))
        sys.stdout.flush()

urllib.urlretrieve('$src', '$dst', reporthook=reporthook)
print('\n')
EOF
        true
    else
        fail "No way to download $src"
    fi
}

export -f __download

function __find_linux_boot_device() {
    local PDEVICE=`stat -c %04D /boot`
    for file in $(find /dev -type b 2>/dev/null) ; do
        local CURRENT_DEVICE=$(stat -c "%02t%02T" $file)
        if [ $CURRENT_DEVICE = $PDEVICE ]; then
            ROOTDEVICE="$file"
            break;
        fi
    done
    echo "$ROOTDEVICE"
}

export -f __find_linux_boot_device

function __find_free_port() {
  local begin_port=$1
  local end_port=$2

  local port=$begin_port
  local ret=$(nc -z 127.0.0.1 $port && echo in use || echo free)
  while [ $port -le $end_port ] && [ "$ret" == "in use" ]
  do
    local port=$[$port+1]
    local ret=$(nc -z 127.0.0.1 $port && echo in use || echo free)
  done

  # manage loop exits
  if [[ $port -gt $end_port ]]
  then
    fail "No free port available between $begin_port and $end_port"
  fi

  echo $port
}

export -f __find_free_port

# Set a parameter in a flat key/value configuration file.
# Read filename, parameter name and parameter value from stdin.
function __file_set() (
    set -o pipefail

    fail() {
        printf 'ERROR: %s\n' "$*" >&2
        exit 1
    }

    # Read arguments without shell interpretation
    IFS= read -r filename || fail "Missing filename"
    IFS= read -r parameter || fail "Missing parameter"
    IFS= read -r value || fail "Missing value"

    if IFS= read -r extra; then
        fail "Multiline arguments are not supported"
    fi

    # Remove leading and trailing spaces and tabs
    trim() {
        local s=$1
        s="${s#"${s%%[![:blank:]]*}"}"
        s="${s%"${s##*[![:blank:]]}"}"
        printf '%s' "$s"
    }

    # Normalize arguments for comparison only
    key=$(trim "$parameter")
    expected=$(trim "$value")

    # Validate parameter name
    [[ -n $key ]] \
        || fail "Parameter name cannot be empty"

    [[ $key != *'='* ]] \
        || fail "Parameter name cannot contain '=': $parameter"

    [[ $key != *'#'* ]] \
        || fail "Parameter name cannot contain '#': $parameter"

    # Check that the configuration file is readable
    [[ -f $filename && -r $filename ]] \
        || fail "Cannot read file: $filename"

    # Determine which line needs to be modified
    find_action() {
        CONF_KEY="$key" CONF_VALUE="$expected" awk '

            function trim(s) {
                sub(/^[[:blank:]]+/, "", s)
                sub(/[[:blank:]]+$/, "", s)
                return s
            }

            BEGIN {
                wanted_key = ENVIRON["CONF_KEY"]
                wanted_value = ENVIRON["CONF_VALUE"]

                active_count = 0
                commented_count = 0
                matching_count = 0
            }

            {
                line = $0

                # Detect and temporarily remove the comment marker
                commented = (line ~ /^[[:blank:]]*#/)

                if (commented)
                    sub(/^[[:blank:]]*#/, "", line)

                # Ignore lines without a key/value separator
                pos = index(line, "=")

                if (pos == 0)
                    next

                # Extract parameter name and value
                name = trim(substr(line, 1, pos - 1))
                value = trim(substr(line, pos + 1))

                # Force string comparisons using the "x" prefix
                if ("x" name != "x" wanted_key)
                    next

                # Process active directives
                if (!commented) {
                    active_count++
                    active_line = NR
                    active_value = value
                    next
                }

                # Process commented directives
                commented_count++
                commented_line = NR

                if ("x" value == "x" wanted_value) {
                    matching_count++
                    matching_line = NR
                }
            }

            END {
                # Multiple active directives are ambiguous
                if (active_count > 1)
                    exit 2

                # Give priority to active directives
                if (active_count == 1) {
                    if ("x" active_value == "x" wanted_value)
                        print "noop"
                    else
                        print active_line

                # Uncomment a unique matching directive
                } else if (matching_count == 1) {
                    print matching_line

                # Uncomment a unique commented directive
                } else if (commented_count == 1) {
                    print commented_line

                # Otherwise, append a new directive
                } else {
                    print "append"
                }
            }

        ' < "$filename"
    }

    # Determine the action to perform
    action=$(find_action) \
        || fail "Cannot select a unique directive for $key in $filename"

    case "$action" in
        noop)
            exit 0
            ;;

        append)
            # Ensure the file ends with a newline
            if [[ -s $filename ]]; then
                last=$(tail -c 1 -- "$filename") \
                    || fail "Cannot read end of $filename"

                if [[ -n $last ]]; then
                    printf '\n' >> "$filename" \
                        || fail "Cannot append to $filename"
                fi
            fi

            # Append the new directive
            printf '%s=%s\n' "$parameter" "$value" >> "$filename" \
                || fail "Cannot append $key to $filename"
            ;;

        *)
            # Escape special characters in the sed replacement
            replacement=$(printf '%s=%s' "$parameter" "$value" \
                | sed 's/[\\&|]/\\&/g') \
                || fail "Cannot escape replacement for $key"

            # Replace the selected line
            sed -i --follow-symlinks -- \
                "${action}s|.*|${replacement}|" "$filename" \
                || fail "Cannot update $key in $filename"
            ;;
    esac

    # Verify the expected configuration
    action=$(find_action) \
        || fail "Cannot verify $key in $filename"

    [[ $action == noop ]] \
        || fail "Expected $parameter=$value in $filename"
)

export -f __file_set
