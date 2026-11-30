# emerge-cool

Runs [`emerge`](https://wiki.gentoo.org/wiki/Emerge) on all CPU cores, but with a lower CPU clock,
so a laptop does not overheat — or shut down — during long builds.

## Why not fewer jobs

Setting [`MAKEOPTS`](https://wiki.gentoo.org/wiki/MAKEOPTS) to `--jobs 1` keeps a laptop cool,
but leaves the other cores idle.

The highest clocks cost the most heat: power grows roughly with clock × voltage²,
and the CPU needs a higher voltage for a higher clock.
All cores at a lower clock build faster than one core at full clock, for less heat.

emerge-cool lowers
[`scaling_max_freq`](https://www.kernel.org/doc/html/latest/admin-guide/pm/cpufreq.html#policy-interface-in-sysfs)
of every cpufreq policy while `emerge` runs,
and restores the previous limits when `emerge` exits, including on Ctrl-C.

## Install

From [vitaly-zdanevich-overlay](https://github.com/vitaly-zdanevich/gentoo-overlay):

```sh
eselect repository enable vitaly-zdanevich-overlay
emaint sync -r vitaly-zdanevich-overlay
emerge --ask app-portage/emerge-cool
```

Or by hand:

```sh
install -m 755 emerge-cool /usr/local/sbin/
install -m 644 emerge-cool.conf /etc/
```

## Usage

As root, with the same arguments as `emerge`:

```sh
emerge-cool --ask --update --deep --newuse @world
```

Let [`MAKEOPTS`](https://wiki.gentoo.org/wiki/MAKEOPTS) use all threads: in `/etc/portage/make.conf`,
or for one run, without touching it:

```sh
MAKEOPTS='--jobs 8' emerge-cool --ask www-client/firefox
```

Check that the cap holds while the build runs: every CPU should stay at or below it.

```sh
grep MHz /proc/cpuinfo
```

If the CPUs run above the cap, see [turbo-activation-ratio](#turbo-activation-ratio).

## Configuration

Set the cap in MHz in `/etc/emerge-cool.conf`:

```sh
EMERGE_COOL_MAX_MHZ=2200
```

Or for one run:

```sh
EMERGE_COOL_MAX_MHZ=1800 emerge-cool --oneshot sys-devel/gcc
```

To find the right value, watch the temperature during a long build, such as `sys-devel/gcc`:

```sh
watch -n2 sensors
```

Lower the cap if the CPU still gets close to its limit; raise it if the CPU stays cool.

## turbo-activation-ratio

On some Intel laptops, the CPU ignores the cap: every CPU runs at the base clock while emerge-cool runs.

Clock requests at or above the turbo activation ratio (MSR `0x64C`) count as turbo requests.
Some BIOSes set it to the ratio of a lower configurable TDP level, while the CPU runs its nominal level.
The BIOS of a ThinkPad T430 with an i7-3940XM sets 20, the 2.0 GHz ratio of its 45 W level,
while the CPU runs its 3.0 GHz level. With turbo disabled, the CPU answers every request from 2.0 GHz up,
including the 2.2 GHz cap, with 3.0 GHz at full voltage. It also heats the laptop outside builds:
any moderate load pins all cores at 3.0 GHz.

`turbo-activation-ratio` sets the register to the nominal ratio minus one, the value the kernel's
[intel_pstate](https://www.kernel.org/doc/html/latest/admin-guide/pm/intel_pstate.html) driver expects.
It never lowers the register, and does nothing if the BIOS locked it.
It prints a line when it changed something.

The register goes back to the BIOS value at every boot, so run it at boot. With OpenRC:

```sh
rc-update add turbo-activation-ratio boot
rc-service turbo-activation-ratio start
```

With systemd:

```sh
systemctl enable --now turbo-activation-ratio.service
```

The sleep hook sets it again after resume, where the service is enabled.

By hand, with OpenRC and elogind:

```sh
install -m 755 turbo-activation-ratio /usr/sbin/
install -m 755 openrc/turbo-activation-ratio /etc/init.d/
install -m 755 system-sleep/turbo-activation-ratio /etc/elogind/system-sleep/
```

It needs a kernel with `CONFIG_X86_MSR`.

## Limitations

- Needs root and a kernel with `CONFIG_CPU_FREQ`.
- Only one emerge-cool runs at a time: a second one exits with an error.
  Plain `emerge` still works next to it.

## Tests

```sh
tests/emerge-cool.sh
tests/turbo-activation-ratio.sh
```

`tests/emerge-cool.sh` runs emerge-cool as a regular user against a fake cpufreq sysfs,
as fake root in a user namespace (`unshare -r`), with a stub `emerge`:
capping and restoring, the config, bad input, Ctrl-C, SIGTERM and a second instance.

`tests/turbo-activation-ratio.sh` runs turbo-activation-ratio against fake MSR devices:
raising the ratio, keeping other bits, never lowering it, a locked register, and the errors.

CI runs them, shellcheck, and a compile check of turbo-activation-ratio on every push and pull request.
