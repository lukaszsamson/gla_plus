# . env.sh 27|28|29: the toolchain of one pair and a build directory for it
case $1 in
  27) ex=1.19.7-otp-27 otp=27.3.4.21 ;;
  28) ex=1.20.5-otp-28 otp=28.5.0.11 ;;
  29) ex=1.21.0-rc.0-otp-29 otp=29.2.1 ;;
  *) echo "which pair? 27, 28 or 29" >&2; exit 1 ;;
esac
elixir_dir=$(asdf where elixir "$ex") || exit 1
erlang_dir=$(asdf where erlang "$otp") || exit 1
PATH="$elixir_dir/bin:$erlang_dir/bin:$PATH"
export PATH MIX_ENV=test
export MIX_DEPS_PATH=${MIX_DEPS_PATH:-$PWD/deps}
export MIX_BUILD_PATH=${MIX_BUILD_ROOT:-$PWD/_build}/ds_$1
export DS_OUT=${DS_OUT_ROOT:-$PWD/_gla/dynamic_supervisor}/$1
