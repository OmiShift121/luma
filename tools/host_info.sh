# host_info.sh SOURCE_DATE_EPOCH MAKEFLAGS MAKE_PID - what the Makefile needs to know, in one line:
# system processor version edition commit full-commit build-date cores
# "none" stands for a missing commit; cores is 0 when make was already told how many jobs to run.
epoch=$1 flags=$2 make=$3
set -- $(uname -sm)
os=$1 arch=$2

read -r version < VERSION
major=${version%%.*} minor=${version#*.}
minor=${minor%%.*}
edition=2027
if [ "$major" -eq 0 ] && [ "$minor" -lt 11 ]; then edition=2026; fi

commit=$(git rev-parse HEAD 2>/dev/null) || commit=none
short=none
if [ "$commit" != none ]; then short=$(git rev-parse --short=7 HEAD); fi

if [ -z "$epoch" ]; then
    day=$(date +%F)
else
    case $os in
        Darwin|FreeBSD) day=$(date -u -r "$epoch" +%F) ;;
        *)              day=$(date -u -d "@$epoch" +%F) ;;
    esac
fi

if [ -z "$flags" ]; then flags=$(ps -o args= -p "$make" 2>/dev/null); fi
case " $flags " in
    *" -j"*|*" --jobs"*) cores=0 ;;
    *) cores=$(nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 1) ;;
esac

echo "$os $arch $version $edition $short $commit $day $cores"
