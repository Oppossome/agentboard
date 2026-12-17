# sh start.sh INPUT OUTPUT PROGRAM ARGS...
#
# Runs a program for the runner and ends it, with everything it started, as soon as the
# runner closes our input or is gone. INPUT is a file that the program reads. OUTPUT is a
# file for what it prints, or - to send that back.
input=$1
output=$2
shift 2

# No files for debugging crashes, and no file larger than 2 GB.
ulimit -c 0
ulimit -f 4194304 2>/dev/null || ulimit -f 2097152

exec 3<&0
if [ "$output" = - ]; then
  "$@" <"$input" 2>&1 3<&- &
else
  "$@" <"$input" 2>&1 >"$output" 3<&- &
fi
program=$!
exec 2>/dev/null

# Nothing is ever written to our input, so reading it only ends when it's closed.
(
  read -r _ <&3
  kill -9 "$program"
) >/dev/null 2>&1 &
guard=$!

exec 3<&-
wait "$program"
status=$?
kill -9 "$guard" 2>/dev/null
exit "$status"
