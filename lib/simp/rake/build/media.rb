# frozen_string_literal: true

require 'digest'

module Simp; end
module Simp::Rake; end
module Simp::Rake::Build; end

# Helpers for identifying vendor install media and building ISOs from them
module Simp::Rake::Build::Media
  # `.treeinfo` families that SIMP builds as `RedHat`
  RHEL_FAMILIES = %r{\A(Red Hat|RHEL|CentOS|AlmaLinux|Rocky|Oracle|Scientific)}i.freeze

  # Boot menus in an install tree, and the text in them that is replaced with
  # the ISO's volume label
  BOOT_MENUS = ['isolinux/isolinux.cfg', 'EFI/BOOT/grub.cfg', 'boot/grub2/grub.cfg'].freeze
  LABEL_PLACEHOLDER = '@SIMP_ISO_LABEL@'

  # The MBR boot code that starts isolinux from a USB stick
  ISOHYBRID_MBR = '/usr/share/syslinux/isohdpfx.bin'

  # Returns the `[general]` family, version and arch of a `.treeinfo` file
  # (the productmd INI file at the root of every RHEL-family install tree).
  # Missing values are nil.
  def self.read_treeinfo(file)
    require 'puppet'
    require 'puppet/util/inifile'

    ini = Puppet::Util::IniConfig::PhysicalFile.new(file)
    ini.read
    general = ini.get_section('general')
    h = general ? general.entries.to_h { |k, v| [k, v] } : {}

    ['family', 'version', 'arch'].to_h { |k| [k, h[k]&.strip] }
  end

  # Returns the `[general]` family, version and arch (see `read_treeinfo`)
  # and the `repositories` (see `treeinfo_repositories`) of
  # the `.treeinfo` file in the ISO image `iso`, read with the `isoinfo`
  # executable. Returns nil when the image has no `.treeinfo` file, or when
  # the image or its `.treeinfo` file cannot be read.
  def self.iso_treeinfo(iso, isoinfo = 'isoinfo')
    require 'shellwords'
    require 'tmpdir'

    Dir.mktmpdir do |tmp|
      file = File.join(tmp, 'treeinfo')
      system("#{isoinfo} -R -x /.treeinfo -i #{Shellwords.escape(iso)} > #{Shellwords.escape(file)} 2>/dev/null")
      next if File.empty?(file)

      read_treeinfo(file).merge('repositories' => treeinfo_repositories(file))
    rescue Puppet::Util::IniConfig::IniParseError
      nil
    end
  end

  # Whether the ISO image `iso` is vendor install media with the package
  # repositories that its `.treeinfo` names (`repositories`, from
  # `iso_treeinfo`): each has a `repodata/repomd.xml` in the image, and the
  # image has no `SimpRepos` directory. When the `.treeinfo` names no
  # repository directories, the tree itself is the repository (EL7), and the
  # `repodata/repomd.xml` must be at the top of the image. Boot-only images
  # and ISOs that SIMP built carry a vendor `.treeinfo` too, and are not
  # install media.
  def self.iso_install_media?(iso, repositories, isoinfo = 'isoinfo')
    require 'shellwords'

    toc = `#{isoinfo} -R -f -i #{Shellwords.escape(iso)} 2>/dev/null`.split("\n")
    return false if toc.any? { |entry| entry.start_with?('/SimpRepos/') }

    repodata = repositories.to_a.map { |repo| "/#{repo}/repodata/repomd.xml" }
    repodata = ['/repodata/repomd.xml'] if repodata.empty?
    repodata.all? { |file| toc.include?(file) }
  end

  # Returns the package repository directories at the top of an install
  # tree, from the `repository` of each `[variant-*]` section of its
  # `.treeinfo` file: `AppStream` and `BaseOS` on a RHEL 8 or 9 DVD.
  # Repositories that are the tree itself (`.`) or outside it, and media
  # without variants (EL7), are left out.
  def self.treeinfo_repositories(file)
    require 'puppet'
    require 'puppet/util/inifile'

    ini = Puppet::Util::IniConfig::PhysicalFile.new(file)
    ini.read

    ini.sections.select { |section| section.name.start_with?('variant-') }
       .map { |section| section['repository'].to_s.strip }
       .grep(%r{\A[^./][^/]*\z})
       .uniq
  end

  # Copies each repository directory under `reposync_dir` into the unpacked
  # install tree `dir`.
  #
  # A directory that the tree already has, or that is one of the vendor
  # media's own repositories (`dvd_repos`), replaces the one at the top of
  # the tree. `SimpRepos` replaces the tree's `SimpRepos`. Anything else is
  # copied into `SimpRepos`.
  #
  # The replacements are made first, so that replacing `SimpRepos` cannot
  # remove a repository that was just copied into it.
  def self.copy_reposync_repos(reposync_dir, dir, dvd_repos, verbose: false)
    require 'fileutils'

    simp_repos = File.join(dir, 'SimpRepos')
    FileUtils.mkdir_p(simp_repos, verbose: verbose)

    repos = Dir.glob(File.join(reposync_dir, '*')).select { |x| File.directory?(x) }.map { |x| File.basename(x) }
    replaced, added = repos.partition { |repo| dvd_repos.include?(repo) || File.directory?(File.join(dir, repo)) }

    replaced.each do |repo|
      FileUtils.rm_rf(File.join(dir, repo), verbose: verbose)
      FileUtils.cp_r(File.join(reposync_dir, repo), File.join(dir, repo), verbose: verbose)
    end

    added.each do |repo|
      FileUtils.cp_r(File.join(reposync_dir, repo), File.join(simp_repos, repo), verbose: verbose)
    end
  end

  # Returns the repositories in `dvd_repos` that have no `repodata/repomd.xml`
  # in the install tree `dir`
  def self.missing_repos(dir, dvd_repos)
    dvd_repos.reject { |repo| File.file?(File.join(dir, repo, 'repodata', 'repomd.xml')) }
  end

  # The error for an install tree `dir` whose `.treeinfo` names repositories
  # (`missing`) that it doesn't have. `reposync_dir` is the reposync directory
  # the repositories were copied from, or nil when none was used.
  def self.missing_repos_error(dir, missing, reposync_dir = nil)
    fix = if reposync_dir
            "Add #{missing.map { |repo| "'#{File.join(reposync_dir, repo)}'" }.join(' and ')}, " \
              "or build from install media whose .treeinfo matches the repositories in '#{reposync_dir}'."
          else
            'Check that the install media was unpacked completely.'
          end

    "ERROR: '#{dir}' has no package repository for #{missing.join(', ')}. " \
      "The install media's .treeinfo points the installer at #{(missing.size == 1) ? 'it' : 'them'}. #{fix}"
  end

  # The SIMP build distribution name for a `.treeinfo` family, or nil when
  # the family isn't RHEL-compatible. simp-core keeps one tree for all of
  # them, under `build/distributions/RedHat`.
  def self.baseos(family)
    'RedHat' if family.to_s.match?(RHEL_FAMILIES)
  end

  # The volume label for an ISO of SIMP `simpver`. The installer finds its
  # media by label, and udev escapes characters such as the `~` of a
  # pre-release version in `/dev/disk/by-label`, so they are replaced with `-`.
  # ISO 9660 labels have at most 32 characters.
  def self.iso_label(simpver)
    "SIMP-#{simpver}".gsub(%r{[^A-Za-z0-9._+-]}, '-')[0, 32]
  end

  # Replaces `LABEL_PLACEHOLDER` with `label` in the boot menus of the
  # install tree `dir`. Returns the menus that had it, relative to `dir`.
  # Menus with the placeholder find the media by label, so they work from a
  # USB stick as well as a DVD.
  def self.fill_menu_labels(dir, label)
    BOOT_MENUS.select do |menu|
      file = File.join(dir, menu)
      next false unless File.file?(file)

      content = File.read(file)
      next false unless content.include?(LABEL_PLACEHOLDER)

      File.write(file, content.gsub(LABEL_PLACEHOLDER, label))
    end
  end

  # Copies the UEFI menu of the install tree `dir` into its
  # `images/efiboot.img`. UEFI firmware that boots a USB stick from its
  # partition table reads the menu there, which is otherwise the vendor's.
  # The image's checksum in `.treeinfo` is updated to match.
  def self.copy_menu_to_efiboot(dir)
    image = File.join(dir, 'images', 'efiboot.img')
    menu = File.join(dir, 'EFI', 'BOOT', 'grub.cfg')
    return unless File.file?(image) && File.file?(menu)

    # EL8's mtools rejects the EL8 image: its size is not a whole number of tracks
    unless system({ 'MTOOLS_SKIP_CHECK' => '1' }, 'mcopy', '-o', '-i', image, menu, '::/EFI/BOOT/grub.cfg')
      raise("Error: Could not copy '#{menu}' into '#{image}' with mcopy. Is mtools installed?")
    end

    update_treeinfo_checksum(dir, 'images/efiboot.img')
  end

  # Updates the sha256 checksum that the `.treeinfo` file of the install tree
  # `dir` lists for `path`, a file in that tree. Does nothing when there is no
  # `.treeinfo` file, or it lists no sha256 checksum for `path`.
  def self.update_treeinfo_checksum(dir, path)
    treeinfo = File.join(dir, '.treeinfo')
    return unless File.file?(treeinfo)

    old = File.read(treeinfo)
    new = old.sub(%r{^(#{Regexp.escape(path)}\s*=\s*sha256:)\h+}) do
      "#{Regexp.last_match(1)}#{Digest::SHA256.file(File.join(dir, path)).hexdigest}"
    end
    File.write(treeinfo, new) unless new == old
  end

  # Returns the arguments for `xorrisofs` (or `mkisofs`) to make a bootable
  # ISO of `dir`, booting with whichever El Torito images `dir` has:
  # `isolinux/isolinux.bin` for BIOS and `images/efiboot.img` for UEFI.
  #
  # `isohybrid_mbr` is the MBR boot code (`ISOHYBRID_MBR`) to also make the
  # ISO bootable from a USB stick. It needs `xorrisofs`, and is not used when
  # `dir` has no isolinux.
  #
  # `-r` makes root own every file. EL8's `xorrisofs` has no `-uid` or `-gid`.
  def self.mkisofs_args(dir, label, output, isohybrid_mbr: nil)
    bios = File.exist?(File.join(dir, 'isolinux', 'isolinux.bin'))
    uefi = File.exist?(File.join(dir, 'images', 'efiboot.img'))

    unless bios || uefi
      raise("Error: '#{dir}' has neither isolinux/isolinux.bin (BIOS) nor images/efiboot.img (UEFI) to boot from")
    end

    hybrid = bios && isohybrid_mbr
    if hybrid && !File.file?(isohybrid_mbr)
      raise("Error: Could not find '#{isohybrid_mbr}' to make the ISO bootable from USB. Please install syslinux.")
    end

    args = ['-A', label, '-V', label, '-volset', label,
            '-J', '-joliet-long', '-r', '-v', '-c', 'boot.cat']
    args += ['-isohybrid-mbr', isohybrid_mbr] if hybrid
    args += ['-b', 'isolinux/isolinux.bin', '-boot-load-size', '4', '-boot-info-table', '-no-emul-boot'] if bios
    args << '-eltorito-alt-boot' if bios && uefi
    args += ['-e', 'images/efiboot.img', '-no-emul-boot'] if uefi
    # Applies to the boot image before it, so it must follow the UEFI one
    args << '-isohybrid-gpt-basdat' if hybrid && uefi
    # A full path: xorrisofs doesn't match 'lost+found' as a bare name
    args + ['-m', 'TRANS.TBL', '-m', File.join(dir, 'lost+found'), '-o', output, dir]
  end
end
