# . env.sh 28|29: the toolchain of one pair, a build directory for GLA+ and one
# for Horde. Everything that is made goes under _gla/horde (git-ignored).
case $1 in
  28) ex=1.20.5-otp-28 otp=28.5.0.11 ;;
  29) ex=1.21.0-rc.0-otp-29 otp=29.2.1 ;;
  *) echo "which pair? 28 or 29" >&2; exit 1 ;;
esac
elixir_dir=$(asdf where elixir "$ex") || exit 1
erlang_dir=$(asdf where erlang "$otp") || exit 1
PATH="$elixir_dir/bin:$erlang_dir/bin:$PATH"
export PATH
export HORDE_OUT=${HORDE_OUT_ROOT:-$PWD/_gla/horde}/$1
# the beams of Horde and its dependencies: $HORDE_LIBS/NAME/ebin
export HORDE_LIBS=$HORDE_OUT/build/lib
