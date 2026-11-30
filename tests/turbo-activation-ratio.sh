#!/bin/bash
# Tests for turbo-activation-ratio: runs it against fake /dev/cpu/*/msr devices, which are sparse files.
# Usage: tests/turbo-activation-ratio.sh
set -u

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cpus=4
failures=0
n=0

tmp=$(mktemp -d)
trap 'rm -rf "${tmp}"' EXIT

# turbo-activation-ratio with its MSR directory pointed into ${tmp}
sed -e "s|^MSR_DIR = .*|MSR_DIR = '${tmp}/cpu'|" "${repo}/turbo-activation-ratio" > "${tmp}/turbo-activation-ratio"
if ! grep -q "^MSR_DIR = '${tmp}/cpu'$" "${tmp}/turbo-activation-ratio"; then
	echo 'Cannot point the MSR directory of turbo-activation-ratio into the test directory' >&2
	exit 1
fi

# msr_write <cpu> <register> <value>
msr_write() {
	python3 -I -c 'import os, struct, sys
fd = os.open(sys.argv[1], os.O_RDWR | os.O_CREAT)
os.pwrite(fd, struct.pack("<Q", int(sys.argv[3], 0)), int(sys.argv[2], 0))' "${tmp}/cpu/$1/msr" "$2" "$3"
}

# msr_read <cpu> <register>: prints the value in hex
msr_read() {
	python3 -I -c 'import os, struct, sys
fd = os.open(sys.argv[1], os.O_RDONLY)
print(hex(struct.unpack("<Q", os.pread(fd, 8, int(sys.argv[2], 0)))[0]))' "${tmp}/cpu/$1/msr" "$2"
}

# Fresh CPUs, each with the given nominal ratio and turbo activation ratio register.
# reset <nominal> <turbo activation ratio register>
reset() {
	local i
	rm -rf "${tmp}/cpu" "${tmp}/out"
	for (( i = 0; i < cpus; i++ )); do
		mkdir -p "${tmp}/cpu/${i}"
		msr_write "${i}" 0x648 "$1"
		msr_write "${i}" 0x64c "$2"
	done
}

# The turbo activation ratio registers of all CPUs, space-separated.
registers() {
	local i out=()
	for (( i = 0; i < cpus; i++ )); do
		out+=("$(msr_read "${i}" 0x64c)")
	done
	echo "${out[*]}"
}

# The same register value for every CPU, space-separated.
all() {
	local i out=()
	for (( i = 0; i < cpus; i++ )); do
		out+=("$1")
	done
	echo "${out[*]}"
}

run() {
	python3 -I "${tmp}/turbo-activation-ratio" > "${tmp}/out" 2>&1
}

check() {
	[[ $2 == "$3" ]] && return
	echo "    ${1}: expected '${2}', got '${3}'"
	fail=1
}

t() {
	local log
	n=$(( n + 1 ))
	if log=$(fail=0; "$2"; exit "${fail}"); then
		echo "ok ${n} - ${1}"
	else
		echo "not ok ${n} - ${1}"
		[[ -n ${log} ]] && echo "${log}"
		failures=$(( failures + 1 ))
	fi
}

test_raises_low_ratio() {
	reset 30 20
	run
	local rc=$?
	check 'exit code' 0 "${rc}"
	check 'message' 'turbo-activation-ratio: set to 29 on CPU 0: 20, 1: 20, 2: 20, 3: 20' "$(< "${tmp}/out")"
	check 'registers' "$(all 0x1d)" "$(registers)"
}

test_keeps_other_bits() {
	reset 30 0x4000000114
	run
	check 'registers' "$(all 0x400000011d)" "$(registers)"
}

test_keeps_ratio_already_set() {
	reset 30 29
	run
	local rc=$?
	check 'exit code' 0 "${rc}"
	check 'message' '' "$(< "${tmp}/out")"
	check 'registers' "$(all 0x1d)" "$(registers)"
}

test_never_lowers() {
	reset 30 32
	run
	check 'registers' "$(all 0x20)" "$(registers)"
}

test_refuses_locked() {
	reset 30 0x80000014
	run
	local rc=$?
	check 'exit code' 1 "${rc}"
	check 'message' 'turbo-activation-ratio: locked by the BIOS at 20' "$(< "${tmp}/out")"
	check 'registers' "$(all 0x80000014)" "$(registers)"
}

test_skips_cpu_without_configurable_tdp() {
	reset 0 0
	run
	local rc=$?
	check 'exit code' 0 "${rc}"
	check 'registers' "$(all 0x0)" "$(registers)"
}

test_fails_without_msr_devices() {
	reset 30 20
	rm -rf "${tmp}/cpu"
	mkdir "${tmp}/cpu"
	run
	local rc=$?
	check 'exit code' 1 "${rc}"
	check 'message' "turbo-activation-ratio: no ${tmp}/cpu/*/msr: is CONFIG_X86_MSR enabled, or the msr module loaded?" \
		"$(< "${tmp}/out")"
}

test_fails_on_unreadable_nominal_ratio() {
	reset 30 20
	: > "${tmp}/cpu/0/msr"
	run
	local rc=$?
	check 'exit code' 1 "${rc}"
	check 'message' 'turbo-activation-ratio: cannot read the nominal ratio (MSR 0x648): [Errno 5] Input/output error' \
		"$(< "${tmp}/out")"
}

t 'raises a low turbo activation ratio to the nominal ratio minus one on every CPU' test_raises_low_ratio
t 'keeps the other bits of the register' test_keeps_other_bits
t 'leaves a ratio that is already the nominal ratio minus one' test_keeps_ratio_already_set
t 'never lowers the ratio' test_never_lowers
t 'refuses a register locked by the BIOS' test_refuses_locked
t 'does nothing on a CPU without configurable TDP' test_skips_cpu_without_configurable_tdp
t 'fails clearly without MSR devices' test_fails_without_msr_devices
t 'fails clearly when the nominal ratio cannot be read' test_fails_on_unreadable_nominal_ratio

echo "1..${n}"
if (( failures )); then
	echo "${failures} of ${n} tests failed"
	exit 1
fi
