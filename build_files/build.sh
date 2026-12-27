#!/bin/bash

set -ouex pipefail


FEDORA_VER="$(rpm -E %fedora)"

# non-RPM components for the bill of packages; RPMs are added in the clean up section
BILL_EXTRAS=/tmp/bill-extras.txt
: >"${BILL_EXTRAS}"

# a GitHub repo's latest release tag, read from the releases/latest redirect (no rate-limited API)
latest_release() {
  local url
  url=$(curl -fsSLI -o /dev/null -w '%{url_effective}' "https://github.com/$1/releases/latest")
  [[ ${url} == */releases/tag/* ]] || { echo "no release found for $1: ${url}" >&2; return 1; }
  echo "${url##*/tag/}"
}


###
### various vanity changes
###

/ctx/branding.sh


###
### manage root-level packages
###

# packages from fedora repos
dnf5 install -y $(</ctx/packages.txt)

# install VS Code
# https://code.visualstudio.com/docs/setup/linux#_rhel-fedora-and-centos-based-distributions
rpm --import https://packages.microsoft.com/keys/microsoft.asc && \
echo -e "[code]\nname=Visual Studio Code\nbaseurl=https://packages.microsoft.com/yumrepos/vscode\nenabled=1\nautorefresh=1\ntype=rpm-md\ngpgcheck=1\ngpgkey=https://packages.microsoft.com/keys/microsoft.asc" | tee /etc/yum.repos.d/vscode.repo > /dev/null
dnf5 install -y code

# install tailscale
# https://tailscale.com/kb/1511/install-fedora-2
dnf5 config-manager addrepo --from-repofile=https://pkgs.tailscale.com/stable/fedora/tailscale.repo
dnf5 install -y tailscale
# uncomment to turn on tailscale by default
# systemctl enable tailscaled

# install obscura
# https://obscura.com/download/linux/#download_option=fedora
# rpm --import https://linux-pkgs.obscura.com/rpm/RPM-GPG-KEY-obscura
# dnf5 install -y https://linux-pkgs.obscura.com/rpm/obscura-repository.rpm
# dnf5 install -y obscura

# install ghostty
# https://ghostty.org/docs/install/binary#fedora
dnf5 -y copr enable scottames/ghostty
dnf5 install -y ghostty
dnf5 copr remove scottames/ghostty

# remove the firefox RPM that's missing codecs
dnf5 remove -y firefox


###
### virtualization and containers
###

dnf5 group install -y --with-optional virtualization
systemctl enable libvirtd

systemctl enable podman.socket


###
### image signing
###

# require CI's cosign signature on this image (only enforced after `bootc switch --enforce-container-sigpolicy`)
# key: Containerfile copies cosign.pub; signatures are found via /etc/containers/registries.d/orcus.yaml
jq '.transports.docker["ghcr.io/cameronwp/orcus"] = [{
      "type": "sigstoreSigned",
      "keyPath": "/etc/pki/containers/orcus.pub",
      "signedIdentity": {"type": "matchRepository"}
    }]' /etc/containers/policy.json >/tmp/policy.json
install -m 644 /tmp/policy.json /etc/containers/policy.json


###
### Doom Emacs
###

# read-only core doom. the per-user state lives in $DOOMLOCALDIR (see /usr/lib/environment.d/60-doomemacs.conf)
git clone --depth 1 --recurse-submodules --shallow-submodules https://github.com/doomemacs/doomemacs /usr/share/doomemacs
ln -s /usr/share/doomemacs/bin/doom /usr/bin/doom
# track version of doom
echo "git:doomemacs/doomemacs $(git -C /usr/share/doomemacs rev-parse HEAD)" >>"${BILL_EXTRAS}"
git -C /usr/share/doomemacs submodule foreach --quiet \
  'echo "git:doomemacs/doomemacs/${sm_path} $(git rev-parse HEAD)"' >>"${BILL_EXTRAS}"

# https://github.com/jessfraz/dockfmt/releases
DOCKFMT_VERSION="v0.3.3"
DOCKFMT_SHA256="f6bc025739cf4f56287e879c75c11cc73ebafdf93a57c9bcd8805d1ab82434a0"
curl -fSL "https://github.com/jessfraz/dockfmt/releases/download/${DOCKFMT_VERSION}/dockfmt-linux-amd64" -o "/tmp/dockfmt"
echo "${DOCKFMT_SHA256} /tmp/dockfmt" | sha256sum -c -
install /tmp/dockfmt /usr/bin/
# track version of dockfmt
echo "github:jessfraz/dockfmt ${DOCKFMT_VERSION}" >>"${BILL_EXTRAS}"

# remove old desktop files for emacs before copying our custom file over later
rm /usr/share/applications/emacs.desktop /usr/share/applications/emacs-mail.desktop

# sync doom packages when users log in
systemctl --global enable doom-update.service


###
### oh-my-zsh
###

git clone --depth 1 https://github.com/ohmyzsh/ohmyzsh /usr/share/oh-my-zsh
# track version of omz
echo "git:ohmyzsh/ohmyzsh $(git -C /usr/share/oh-my-zsh rev-parse HEAD)" >>"${BILL_EXTRAS}"


###
### framework
###

# https://github.com/FrameworkComputer/framework-system?tab=readme-ov-file#installation
FRAMEWORK_TOOL_VERSION=$(latest_release FrameworkComputer/framework-system)
wget -q -O /tmp/framework_tool "https://github.com/FrameworkComputer/framework-system/releases/download/${FRAMEWORK_TOOL_VERSION}/framework_tool"
install /tmp/framework_tool /usr/bin/
# track version of framework_tool
echo "github:FrameworkComputer/framework-system ${FRAMEWORK_TOOL_VERSION}" >>"${BILL_EXTRAS}"


###
### gamescope
###

# Terra repo (gamescope build + session packages)
dnf5 -y install --nogpgcheck \
  --repofrompath 'terra,https://repos.fyralabs.com/terra$releasever' \
  terra-release terra-release-extras
rpm --import /etc/pki/rpm-gpg/RPM-GPG-KEY-terra"${FEDORA_VER}"*

# Keep Fedora's gamescope from being pulled back in
# (setopt replaces the exclude list; merge if you already set excludes)
dnf5 -y config-manager setopt "fedora*".exclude="gamescope" "updates*".exclude="gamescope"

# Replace Fedora gamescope if the base image has it, otherwise install fresh
if rpm -q --quiet gamescope; then
  dnf5 -y swap --repo=terra-extras gamescope terra-gamescope
fi

dnf5 -y install \
  terra-gamescope.x86_64 \
  terra-gamescope-libs.x86_64 \
  terra-gamescope-libs.i686 \
  gamescope-session \
  gamescope-session-steam


###
### misc
###

# install typst
TYPST_VERSION=$(latest_release typst/typst)
wget -q -O /tmp/typst-x86_64-unknown-linux-musl.tar.xz "https://github.com/typst/typst/releases/download/${TYPST_VERSION}/typst-x86_64-unknown-linux-musl.tar.xz"
tar -xf /tmp/typst-x86_64-unknown-linux-musl.tar.xz -C /tmp
install /tmp/typst-x86_64-unknown-linux-musl/typst /usr/bin/
# track version of typst
echo "github:typst/typst ${TYPST_VERSION}" >>"${BILL_EXTRAS}"

# lemonade server
# uninstalling in lieu of using a distrobox
# dnf install -y /ctx/rpms/lemonade-server-10.0.0.x86_64.rpm
dnf5 -y copr enable abn/amd-npu
# why the exclude? those two packages use /opt, which isn't in the build env
dnf5 install -y --exclude='fastflowlm-xrt,xrt-*' fastflowlm-hrx


###
### clean up and record package versions
###

dnf5 -y config-manager setopt terra.enabled=0 terra-extras.enabled=0

# fail the build if KDE Frameworks ended up on mixed versions (kirigami-addons has its own versioning)
if [ "$(rpm -qa 'kf6-*' --qf '%{NAME} %{VERSION}\n' | grep -v '^kf6-kirigami-addons' | awk '{print $2}' | sort -u | wc -l)" -ne 1 ]; then
  rpm -qa 'kf6-*' --qf '%{NAME} %{VERSION}\n' | sort
  echo "ERROR: mixed kf6 versions" >&2
  exit 1
fi

# bill of packages: every RPM plus the non-RPM components recorded above, one "<name> <version>" per line.
# CI extracts it to diff against the previous build (.github/scripts/package_diff.py)
mkdir -p /usr/share/orcus
{ rpm -qa --qf '%{NAME}.%{ARCH} %{EVR}\n'; cat "${BILL_EXTRAS}"; } | LC_ALL=C sort >/usr/share/orcus/bill-of-packages.txt

dnf5 clean all
