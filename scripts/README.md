# BoppOS Build & Maintenance Scripts

This directory contains the automation, build, and maintenance scripts for BoppOS (CachyOS-based bootc system).

## Script Catalog

### Core Container Build Scripts
- **`bootc-rootfs.sh`**: Initializes the ostree/bootc sysroot structure (`/sysroot`, `/ostree`, `/var`, `/home`, etc.) and sets up system layout during container image creation.
- **`setup_pacman_repos.sh`**: Imports repository signing keys (`/tmp/keys/*.asc`) and configures pacman mirrorlists and repository priorities.
- **`check-chaotic-keys.sh`**: Read-only check that the committed Chaotic-AUR keys (`files/keys/chaotic-*.asc`) still cover what signs Chaotic's current keyring; `--keyserver` also compares them with the keyserver copies. Exits 2 when they're out of date. Run before every prefetch and weekly by `check-chaotic-keys.yml`.
- **`chaotic-keys-issue.sh`**: Reports out-of-date Chaotic-AUR keys in a GitHub issue labelled `chaotic-keys` (comments on the open one if there is one). The keys are never updated automatically: the issue lists the steps to review and replace them by hand.
- **`install_packages.sh`**: YAML-driven package installer that parses package manifests (`base.yaml`, `plasma.yaml`, `gnome.yaml`, `niri.yaml`, `cinnamon.yaml`) and executes optimized pacman installations.
- **`generate-package-list.sh`**: Queries pacman to generate package manifests (`all-packages.txt`, `cachyos-packages.txt`, `boppos-packages.txt`) for tracking installed packages, and `/usr/share/boppos/chaotic-aur-packages.txt` for `check-vaur.sh`.
- **`apply-update-intervals.py`**: High-performance script setting `user.update-interval` and `user.component` xattr tags via direct Linux kernel syscalls and clamping system cache timestamps for layer determinism.
- **`report-chunkah-layers.sh`**: Rechunks one image and writes its largest layers, by chunkah component, to the step summary. Runs in the v3 PR build so tagging changes show how the layers split.
- **`compare-chunkah-layers.sh`**: Rechunks one image with two chunkah versions and reports how many layer digests the upgrade changes. Runs in the v3 PR build when the pin in `ci/chunkah/Containerfile` changes.

### Security & Auditing Scripts
- **`scan-pkg-cache.sh`**: Pre-build security scanner that audits downloaded pacman package `.pkg.tar.zst` archives and `.INSTALL` scriptlets for obfuscation, network calls, or credential harvesting.
- **`clamscan-prefetch.sh`**: Runs after the package prefetch and scans new package archives, the Homebrew files from the brew image, and the upstream base image rootfs with the `clamav/clamav` container. Clean packages (by SHA-256) and images (by ID) are recorded with the date of the scan in `.clamav_scan_cache` at the root of the package cache, shared by all arches, and skipped on later runs for 7 days (`CLAMAV_RECORD_MAX_AGE_DAYS`); after that they are scanned again with the current signatures. The base image's file record carries the date of its last full scan the same way. `CLAMAV_RESCAN_SINCE=<epoch>` distrusts everything scanned before that time.
- **`.github/workflows/clamav-rescan.yml`** (not a script, listed here because it drives `clamscan-prefetch.sh`): on days 2, 8, 14, 20 and 26 of the month at 02:23 UTC (always an even day: the build cycle runs on odd days, see the workflow), and on demand; planned at 4 hours or more, one job rescans the package caches of v3, v4 and znver4, the brew and tool images and the three base images from scratch (`CLAMAV_RESCAN_SINCE` set to its start), and builds nothing. It waits in the build queue, so it never overlaps a build.
- **`prefetch_extras.sh`**: Runs in the prefetch step. Saves what the offline builds need that is not a pacman package into hidden folders of the package cache: the Flathub remote definition (`.bootstrap/`) a tarball of the pinned commit of each kernel module repo in `kmod_sources.sh` (`.src/`, with the commit hash), and the CachyOS `-dkms` packages whose source the other modules are built from. All of it is ClamAV-scanned with the packages.
- **`kmod_sources.sh`**: Where each out-of-tree kernel module comes from, shared by `prefetch_extras.sh` and `build_kernel_modules.sh`: a CachyOS `-dkms` package, or a third-party repository pinned to a commit hash (the file says how to update a pin).
- **`verify-package-cache.sh`**: Run after the base and flavor builds. Fails if the package cache holds an archive whose name and SHA-256 are not in the ClamAV record, i.e. a pacman call in the build downloaded a package after the prefetch scan.
- **`scan-image-ioc.sh`**: Post-build container image auditor that mounts built container filesystems to inspect for known threat indicators, suspicious systemd service units, eBPF artifacts, and dropped temp files.
- **`check-vaur.sh`**: Warn-only, run after each flavor build. Looks up the image's `[chaotic-aur]` packages (`/usr/share/boppos/chaotic-aur-packages.txt`, written by `generate-package-list.sh`) on [VAUR](https://vaur.butterfly.so), an AUR mirror that rates each PKGBUILD for safety. Warns about packages VAUR rates unsafe, adds a notice for reviewed ones with findings or a score of 5 or more, and writes a table to the step summary. It never fails the build: Chaotic builds from the AUR, not VAUR, and VAUR's rating may be for another PKGBUILD version.
- **`sign.sh`**: Signs built container image tags using `cosign` and exported keys.

### Utility & Data Scripts
- **`generate-icons.py`**: Generates standard Freedesktop icon sizes (`16x16` through `512x512`) from a source PNG image and installs them into `files/base/usr/share/icons/hicolor/`. Needs Pillow (`pip install Pillow`), which is not in `requirements.txt`.
- **`fetch-update-intervals.py`**: Helper utility to aggregate and compute recommended update intervals for system packages into `package-intervals.json`.
- **`scrape-netinstall.py`**: Utility to scrape and inspect CachyOS Calamares netinstall package groups.
- **`package-intervals.json`**: Data file mapping package paths/components to their update interval policies. Lives on the `data` branch (updated every other day by `update-intervals.yml`, before the scheduled builds); the build workflows and `just fetch-data` copy it here.
- **`requirements.txt`**: Hash-pinned Python dependencies of the `update-intervals` workflow, compiled from `requirements.in`.
