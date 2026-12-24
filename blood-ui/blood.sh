# Sourced by check.sh and measure.sh. Sets $blood to Blood 0.0.22: yours if it matches, else a private copy in .tools.
version=0.0.22
sum=c25990eff1787df0a1be04a66173f5f46c32d0c9c90766ec3b28a70d6f17d5c4
blood=$(command -v blood || true)
if [ -z "$blood" ] || ! "$blood" --version 2>/dev/null | grep -qF "$version"; then
    blood="$PWD/blood-ui/.tools/blood-$version/blood"
    if [ ! -x "$blood" ]; then
        echo "Getting Blood $version into blood-ui/.tools"
        mkdir -p "$(dirname "$blood")"
        file="blood-$version-macos-arm64.tar.gz"
        curl -fsSL -o "blood-ui/.tools/$file" "https://github.com/anomalyco/blood/releases/download/v$version/$file"
        echo "$sum  blood-ui/.tools/$file" | shasum -a 256 -c -
        tar xzf "blood-ui/.tools/$file" -C "$(dirname "$blood")"
    fi
fi
