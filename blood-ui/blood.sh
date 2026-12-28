# Sourced by check.sh and measure.sh. Sets $blood to Blood 0.0.25: yours if it matches, else a private copy in .tools.
version=0.0.25
sum=d480f13c805a11a829297fd5dcc9cb0cef71fbcbbacae87725dd3edaabdbe566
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
