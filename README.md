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

Let `MAKEOPTS` in `/etc/portage/make.conf` use all threads, for example `MAKEOPTS="--jobs 8"`.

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

## Limitations

- Needs root and a kernel with `CONFIG_CPU_FREQ`.
- Only one emerge-cool runs at a time: a second one exits with an error.
  Plain `emerge` still works next to it.

## Tests

As a regular user:

```sh
tests/test.sh
```

The tests run emerge-cool against a fake cpufreq sysfs, as fake root in a user namespace (`unshare -r`),
with a stub `emerge`: capping and restoring, the config, bad input, Ctrl-C, SIGTERM and a second instance.
CI runs them and shellcheck on every push and pull request.
