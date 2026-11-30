#!/bin/bash
# Tests for emerge-cool: runs it against a fake cpufreq sysfs, as fake root in a user namespace, with a stub emerge.
# Usage, as a regular user: tests/emerge-cool.sh
set -u

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
policies=8
original=3200000
failures=0
n=0

unset EMERGE_COOL_MAX_MHZ

if (( EUID == 0 )); then
	echo 'Run the tests as a regular user: one test checks that emerge-cool refuses to run without root' >&2
	exit 1
fi
if ! unshare -r true 2> /dev/null; then
	echo 'unshare -r fails: unprivileged user namespaces are disabled' >&2
	echo 'On Ubuntu: sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0' >&2
	exit 1
fi

tmp=$(mktemp -d)
trap 'rm -rf "${tmp}"' EXIT

# emerge-cool with its paths pointed into ${tmp}
sed \
	-e "s|^conf=.*|conf=${tmp}/emerge-cool.conf|" \
	-e "s|^lock=.*|lock=${tmp}/lock|" \
	-e "s|^cpufreq=.*|cpufreq=${tmp}/cpufreq|" \
	"${repo}/emerge-cool" > "${tmp}/emerge-cool"
chmod 755 "${tmp}/emerge-cool"
if [[ $(grep -c "^[a-z]*=${tmp}/" "${tmp}/emerge-cool") -ne 3 ]]; then
	echo 'Cannot point the conf, lock and cpufreq paths of emerge-cool into the test directory' >&2
	exit 1
fi

mkdir "${tmp}/bin"
cat > "${tmp}/bin/emerge" << EOF
#!/bin/bash
# Stub: records its arguments and the limits it runs under, then exits with 3 or sleeps.
echo "\$*" > '${tmp}/args'
cat '${tmp}'/cpufreq/policy*/scaling_max_freq | paste -sd ' ' > '${tmp}/during'
[[ \${1:-} == sleep ]] && exec sleep 30
exit 3
EOF
chmod 755 "${tmp}/bin/emerge"

# Fresh state: every policy at ${original}, the config at 2200 MHz, no stub records.
reset() {
	local i
	rm -rf "${tmp}/cpufreq" "${tmp}/args" "${tmp}/during" "${tmp}/out"
	for (( i = 0; i < policies; i++ )); do
		mkdir -p "${tmp}/cpufreq/policy${i}"
		echo "${original}" > "${tmp}/cpufreq/policy${i}/scaling_max_freq"
	done
	echo 'EMERGE_COOL_MAX_MHZ=2200' > "${tmp}/emerge-cool.conf"
}

# The limits of all policies, space-separated.
limits() {
	cat "${tmp}"/cpufreq/policy*/scaling_max_freq | paste -sd ' '
}

# The same limit for every policy, space-separated.
all() {
	local i out=()
	for (( i = 0; i < policies; i++ )); do
		out+=("$1")
	done
	echo "${out[*]}"
}

emerge_started() {
	[[ -e ${tmp}/args ]] && echo yes || echo no
}

wait_for() {
	local i
	for (( i = 0; i < 100; i++ )); do
		[[ -s $1 ]] && return
		sleep 0.1
	done
	echo "timed out waiting for $1"
	return 1
}

as_root() {
	PATH="${tmp}/bin:${PATH}" unshare -r "${tmp}/emerge-cool" "$@" > "${tmp}/out" 2>&1
}

# Starts emerge-cool with a long emerge in the background, in its own process group like a terminal job,
# and waits until emerge runs. env resets SIGINT, which bash ignores in background jobs of a script.
# Sets long_pid, which is also the process group ID: the job is not a group leader, so setsid does not fork.
start_long() {
	PATH="${tmp}/bin:${PATH}" setsid env --default-signal=INT \
		unshare -r "${tmp}/emerge-cool" sleep > /dev/null 2>&1 &
	long_pid=$!
	wait_for "${tmp}/during" && return
	stop_long KILL
	fail=1
	return 1
}

# Sends a signal to the whole process group of the background emerge-cool, as Ctrl-C does with SIGINT,
# and waits for it to exit. Kills the group if it is still there after 10 seconds.
stop_long() {
	local timer first
	kill -s "$1" -- "-${long_pid}"
	sleep 10 &
	timer=$!
	wait -n -p first "${long_pid}" "${timer}"
	if [[ ${first} == "${timer}" ]]; then
		echo "    emerge-cool did not exit within 10 seconds after SIG${1}"
		kill -s KILL -- "-${long_pid}"
		wait "${long_pid}"
		fail=1
		return
	fi
	kill "${timer}"
	wait "${timer}"
}

check() {
	[[ $2 == "$3" ]] && return
	echo "    ${1}: expected '${2}', got '${3}'"
	fail=1
}

t() {
	local log
	n=$(( n + 1 ))
	reset
	if log=$(fail=0; "$2"; exit "${fail}"); then
		echo "ok ${n} - ${1}"
	else
		echo "not ok ${n} - ${1}"
		[[ -n ${log} ]] && echo "${log}"
		failures=$(( failures + 1 ))
	fi
}

test_caps_and_restores() {
	as_root --ask --update @world
	local rc=$?
	check 'exit code' 3 "${rc}"
	check 'emerge arguments' '--ask --update @world' "$(< "${tmp}/args")"
	check 'limits during emerge' "$(all 2200000)" "$(< "${tmp}/during")"
	check 'limits after emerge' "$(all "${original}")" "$(limits)"
}

test_restores_each_policy() {
	echo 2000000 > "${tmp}/cpufreq/policy3/scaling_max_freq"
	local before
	before=$(limits)
	as_root x
	check 'limits after emerge' "${before}" "$(limits)"
}

test_env_overrides_conf() {
	EMERGE_COOL_MAX_MHZ=1800 as_root x
	check 'limits during emerge' "$(all 1800000)" "$(< "${tmp}/during")"
}

test_default_without_conf() {
	rm "${tmp}/emerge-cool.conf"
	as_root x
	check 'limits during emerge' "$(all 2200000)" "$(< "${tmp}/during")"
}

test_rejects_bad_value() {
	EMERGE_COOL_MAX_MHZ=2.2GHz as_root x
	local rc=$?
	check 'exit code' 1 "${rc}"
	check 'message' "emerge-cool: EMERGE_COOL_MAX_MHZ must be a number of MHz, got '2.2GHz'" "$(< "${tmp}/out")"
	check 'emerge started' no "$(emerge_started)"
	check 'limits' "$(all "${original}")" "$(limits)"
}

test_rejects_non_root() {
	PATH="${tmp}/bin:${PATH}" "${tmp}/emerge-cool" x > "${tmp}/out" 2>&1
	local rc=$?
	check 'exit code' 1 "${rc}"
	check 'message' 'emerge-cool: must run as root, to change the CPU clock limits' "$(< "${tmp}/out")"
	check 'emerge started' no "$(emerge_started)"
}

test_rejects_no_policies() {
	rm -rf "${tmp}/cpufreq"
	mkdir "${tmp}/cpufreq"
	as_root x
	local rc=$?
	check 'exit code' 1 "${rc}"
	check 'emerge started' no "$(emerge_started)"
}

restores_on() {
	start_long || return
	check 'limits during emerge' "$(all 2200000)" "$(limits)"
	stop_long "$1"
	check "limits after SIG${1}" "$(all "${original}")" "$(limits)"
}

test_restores_on_sigint() {
	restores_on INT
}

test_restores_on_sigterm() {
	restores_on TERM
}

test_refuses_second_instance() {
	local rc
	start_long || return
	rm "${tmp}/args"
	as_root x
	rc=$?
	check 'exit code of the second' 1 "${rc}"
	check 'message' 'emerge-cool: another emerge-cool is already running' "$(< "${tmp}/out")"
	check 'second emerge started' no "$(emerge_started)"
	check 'limits while the first runs' "$(all 2200000)" "$(limits)"
	stop_long INT
	check 'limits after the first ends' "$(all "${original}")" "$(limits)"
}

t 'caps every policy while emerge runs, passes arguments and exit code, restores after' test_caps_and_restores
t 'restores the own limit of each policy' test_restores_each_policy
t 'EMERGE_COOL_MAX_MHZ in the environment overrides the config' test_env_overrides_conf
t 'caps to 2200 MHz without a config' test_default_without_conf
t 'rejects a cap that is not a number of MHz' test_rejects_bad_value
t 'refuses to run without root' test_rejects_non_root
t 'refuses to run without cpufreq policies' test_rejects_no_policies
t 'restores the limits on Ctrl-C' test_restores_on_sigint
t 'restores the limits on SIGTERM' test_restores_on_sigterm
t 'refuses a second instance, keeps the cap of the first' test_refuses_second_instance

echo "1..${n}"
if (( failures )); then
	echo "${failures} of ${n} tests failed"
	exit 1
fi
