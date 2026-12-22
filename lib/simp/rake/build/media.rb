# frozen_string_literal: true

require 'digest'
require 'shellwords'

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

  # Directories of the DVD overlay that hold the boot menus: `isolinux` on
  # EL8 and EL9, GRUB2 for BIOS and UEFI on EL10
  BOOT_MENU_DIRS = ['isolinux', 'boot/grub2', 'EFI/BOOT'].freeze

  # The MBR boot code that starts isolinux from a USB stick
  ISOHYBRID_MBR = '/usr/share/syslinux/isohdpfx.bin'

  # The MBR boot code that starts GRUB2 from a USB stick, from the
  # `grub2-pc-modules` package
  GRUB2_HYBRID_MBR = '/usr/lib/grub/i386-pc/boot_hybrid.img'

  # The GPT partition type of an EFI system partition
  ESP_GUID = '28732ac11ff8d211ba4b00a0c93ec93b'

  # The GPT partition type that the vendor's EL10 ISOs give the ISO 9660
  # filesystem in their MBR
  ISO_MBR_PART_TYPE = 'a2a0d0ebe5b9334487c068b6b72699c7'

  # Raises unless `dir` is a DVD overlay that `iso:build` can use: it has the
  # kickstarts (`ks`) and at least one of the boot menu directories
  # (`BOOT_MENU_DIRS`).
  def self.check_overlay(dir)
    unless File.directory?(File.join(dir, 'ks'))
      raise "Environment not suitable: Unable to find directory '#{File.join(dir, 'ks')}'"
    end

    return if BOOT_MENU_DIRS.any? { |menu_dir| File.directory?(File.join(dir, menu_dir)) }

    raise "Environment not suitable: Unable to find a boot menu directory in '#{dir}' " \
          "(one of #{BOOT_MENU_DIRS.join(', ')})"
  end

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

  # Returns the command to read ISO images with: `xorriso`, or `isoinfo` when
  # there is no `xorriso`. Raises when this host has neither.
  def self.iso_reader
    require 'facter'

    # genisoimage, which has isoinfo, is only in EPEL for EL9+
    ['xorriso', 'isoinfo'].find { |cmd| Facter::Core::Execution.which(cmd) } or
      raise('Error: Could not find xorriso or isoinfo to read ISO images. Please install xorriso.')
  end

  # Returns the arguments that make `xorriso` read the ISO image `iso`. Other
  # arguments go after them.
  def self.xorriso_args(iso)
    ['-no_rc', '-osirrox', 'on', '-indev', "stdio:#{File.expand_path(iso)}"]
  end

  # Whether `reader` (see `iso_reader`) is `xorriso`, and not `isoinfo`
  def self.xorriso?(reader)
    File.basename(reader) == 'xorriso'
  end

  # Returns the absolute paths of the files in the ISO image `iso`, read with
  # `reader` (see `iso_reader`). Empty when the image cannot be read.
  #
  # Directories and symlinks are left out: `isoinfo` extracts both as empty
  # files, and an absolute symlink would lead to the build host's own files.
  def self.iso_files(iso, reader = iso_reader)
    if xorriso?(reader)
      command = [reader, *xorriso_args(iso), '-find', '/', '-not', '-type', 'd', '-not', '-type', 'l']
      # Each path is quoted for the shell
      return `#{Shellwords.join(command)} 2>/dev/null`.split("\n").flat_map { |line| Shellwords.split(line) }
    end

    isoinfo_files(`#{Shellwords.join([reader, '-R', '-l', '-i', iso])} 2>/dev/null`)
  end

  # Returns the absolute paths of the regular files in `listing`, the output
  # of `isoinfo -l`. It has a heading for each directory, and then a line like
  # this for each entry, with a space after the name:
  #
  #   -r--r--r--   1    0    0               2 Dec 16 2026 [     34 00]  EULA
  def self.isoinfo_files(listing)
    dir = nil
    files = listing.split("\n").filter_map do |line|
      if (heading = line.match(%r{\ADirectory listing of (/.*)\z}))
        dir = heading[1]
        next
      end

      file = line.match(%r{\A-.*?\[\s*\d+ \d+\]  (.+) \z})
      "#{dir}#{file[1]}" if file
    end
    files.uniq
  end

  # Extracts files from the ISO image `iso` with `reader` (see `iso_reader`).
  # `files` maps the path of each in the image to the path to write it to,
  # in a directory that exists. Returns whether all were extracted.
  def self.extract_iso_files(iso, files, reader = iso_reader)
    unless xorriso?(reader)
      return files.map { |source, target|
        system(reader, '-R', '-x', source, '-i', iso, out: [target, 'w', 0o666], err: File::NULL)
      }.all?
    end

    extract = files.flat_map { |source, target| ['-extract', source, target] }
    extracted = system(reader, *xorriso_args(iso), *extract, out: File::NULL, err: File::NULL)

    # xorriso restores the modes in the image, which are often read-only
    targets = files.values.select { |target| File.file?(target) && !File.symlink?(target) }
    File.chmod(0o666 & ~File.umask, *targets)

    extracted ? true : false
  end

  # Returns the `[general]` family, version and arch (see `read_treeinfo`)
  # and the `repositories` (see `treeinfo_repositories`) of
  # the `.treeinfo` file in the ISO image `iso`, read with `reader`
  # (see `iso_reader`). Returns nil when the image has no `.treeinfo` file, or
  # when the image or its `.treeinfo` file cannot be read.
  def self.iso_treeinfo(iso, reader = iso_reader)
    require 'tmpdir'

    Dir.mktmpdir do |tmp|
      file = File.join(tmp, 'treeinfo')
      extract_iso_files(iso, { '/.treeinfo' => file }, reader)
      next unless File.size?(file)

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
  def self.iso_install_media?(iso, repositories, reader = iso_reader)
    toc = iso_files(iso, reader)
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

  # The name of the OS on install media with `.treeinfo` family `family`,
  # for use in a file name: `Oracle Linux` is `OracleLinux`. Nil when the
  # family is empty.
  def self.media_name(family)
    name = family.to_s.gsub(%r{[^A-Za-z0-9]}, '')
    name unless name.empty?
  end

  # The release of the install media unpacked in `dir`, whose `.treeinfo`
  # gives `version`. Some vendors' `.treeinfo` has only the major version
  # (AlmaLinux 9.8 says `9`). The second line of `.discinfo` then names the
  # full release (`AlmaLinux 9.8`), and that is used when it extends
  # `version`. Otherwise `version` is returned as it is.
  def self.media_version(dir, version)
    return version if version.nil? || version.include?('.')

    discinfo = File.join(dir, '.discinfo')
    return version unless File.file?(discinfo)

    release = File.readlines(discinfo)[1].to_s.split.last.to_s
    release.start_with?("#{version}.") ? release : version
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

  # Whether a boot menu in the DVD overlay tarball `tarball` has
  # `LABEL_PLACEHOLDER`, so that its ISO will also boot from a USB stick
  def self.usb_boot_tarball?(tarball)
    require 'open3'

    # tar reports the menus that the overlay doesn't have as errors
    menus, = Open3.capture2('tar', '-xzOf', tarball, *BOOT_MENUS.map { |menu| "./#{menu}" }, err: File::NULL)
    menus.include?(LABEL_PLACEHOLDER)
  end

  # How the install tree `dir` boots with BIOS: `:isolinux` (EL8, EL9),
  # `:grub2` (EL10), or nil when it doesn't
  def self.bios_boot(dir)
    return :isolinux if File.exist?(File.join(dir, 'isolinux', 'isolinux.bin'))

    :grub2 if File.exist?(File.join(dir, 'images', 'eltorito.img'))
  end

  # Returns the command to make ISOs with: `xorrisofs`, or `mkisofs` when
  # there is no `xorrisofs`. Raises when this host has neither.
  def self.mkisofs_command
    require 'facter'

    # xorriso's mkisofs emulation; genisoimage isn't in EL9+
    ['xorrisofs', 'mkisofs'].find { |cmd| Facter::Core::Execution.which(cmd) } or
      raise('Error: Could not find xorrisofs or mkisofs. Please install xorriso.')
  end

  # Returns the command to make an ISO of the install tree `dir` with
  # (`xorrisofs` or `mkisofs`). Raises when this host lacks something that the
  # ISO needs. `usb_boot` is whether it must also boot from a USB stick.
  def self.iso_command(dir, usb_boot)
    require 'facter'

    command = mkisofs_command
    bios = bios_boot(dir)
    unless command == 'xorrisofs'
      raise('Error: The ISO must be built with xorrisofs to boot from USB. Please install xorriso.') if usb_boot
      # genisoimage has no --grub2-boot-info
      raise('Error: The ISO must be built with xorrisofs to boot with GRUB2. Please install xorriso.') if bios == :grub2
    end

    return command unless usb_boot

    check_boot_code(ISOHYBRID_MBR, 'syslinux') if bios == :isolinux
    check_boot_code(GRUB2_HYBRID_MBR, 'grub2-pc-modules') if bios == :grub2
    if File.file?(File.join(dir, 'images', 'efiboot.img')) && !Facter::Core::Execution.which('mcopy')
      raise('Error: Could not find mcopy to make the ISO bootable from USB. Please install mtools.')
    end

    command
  end

  # Raises unless the MBR boot code `mbr`, from `package`, is on this host
  def self.check_boot_code(mbr, package)
    return if File.file?(mbr)

    raise("Error: Could not find '#{mbr}' to make the ISO bootable from USB. Please install #{package}.")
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

  # Hard-links the installer's kernel and initrd in `isolinux/` of the install
  # tree `dir` to the copies in `images/pxeboot/`, when they are identical.
  # EL8 and EL9 media have both, and the ISO holds the data of hard-linked
  # files only once.
  def self.link_duplicate_boot_files(dir)
    ['vmlinuz', 'initrd.img'].each do |name|
      original = File.join(dir, 'images', 'pxeboot', name)
      duplicate = File.join(dir, 'isolinux', name)
      next unless File.file?(original) && File.file?(duplicate)
      next if File.identical?(original, duplicate) || !FileUtils.compare_file(original, duplicate)

      FileUtils.ln(original, duplicate, force: true)
    end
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
  # `isolinux/isolinux.bin` (EL8, EL9) or `images/eltorito.img` (EL10) for
  # BIOS, and `images/efiboot.img` for UEFI.
  #
  # `isohybrid_mbr` and `grub2_mbr` are the MBR boot code (`ISOHYBRID_MBR` and
  # `GRUB2_HYBRID_MBR`) to also make the ISO bootable from a USB stick. The one
  # for the BIOS boot image of `dir` is used, and the ISO is USB bootable only
  # if it is given. It needs `xorrisofs`.
  #
  # USB boot with UEFI needs an EFI system partition. With isolinux it is
  # `images/efiboot.img`, found through the hybrid GPT. With GRUB2 it is a
  # partition appended to the ISO, with the same contents, as on the vendor's
  # EL10 media.
  #
  # `-r` makes root own every file. EL8's `xorrisofs` has no `-uid` or `-gid`.
  def self.mkisofs_args(dir, label, output, isohybrid_mbr: nil, grub2_mbr: nil)
    syslinux = bios_boot(dir) == :isolinux
    grub2 = bios_boot(dir) == :grub2
    uefi = File.exist?(File.join(dir, 'images', 'efiboot.img'))

    unless syslinux || grub2 || uefi
      raise("Error: '#{dir}' has none of isolinux/isolinux.bin or images/eltorito.img (BIOS) and images/efiboot.img (UEFI) to boot from")
    end

    mbr = grub2 ? grub2_mbr : (isohybrid_mbr if syslinux)
    check_boot_code(mbr, grub2 ? 'grub2-pc-modules' : 'syslinux') if mbr

    args = ['-A', label, '-V', label, '-volset', label,
            '-J', '-joliet-long', '-r', '-v', '-c', 'boot.cat']
    args += grub2_usb_args(dir, mbr, uefi) if grub2 && mbr
    args += ['-isohybrid-mbr', mbr] if syslinux && mbr
    args += ['-b', 'isolinux/isolinux.bin', '-boot-load-size', '4', '-boot-info-table', '-no-emul-boot'] if syslinux
    args += ['-b', 'images/eltorito.img', '-no-emul-boot', '-boot-load-size', '4', '-boot-info-table', '--grub2-boot-info'] if grub2
    args << '-eltorito-alt-boot' if (syslinux || grub2) && uefi
    if uefi
      efi_image = (grub2 && mbr) ? '--interval:appended_partition_2:all::' : 'images/efiboot.img'
      args += ['-e', efi_image, '-no-emul-boot']
    end
    # Applies to the boot image before it, so it must follow the UEFI one
    args << '-isohybrid-gpt-basdat' if syslinux && mbr && uefi
    # A full path: xorrisofs doesn't match 'lost+found' as a bare name
    args + ['-m', 'TRANS.TBL', '-m', File.join(dir, 'lost+found'), '-o', output, dir]
  end

  # Returns the arguments that put GRUB2 boot code in the MBR of the ISO, and
  # the GPT partition table that UEFI firmware reads from a USB stick, with
  # `images/efiboot.img` of `dir` as its EFI system partition when `uefi`.
  # They give the ISO the layout of the vendor's EL10 media.
  def self.grub2_usb_args(dir, mbr, uefi)
    args = ['--grub2-mbr', mbr, '--protective-msdos-label', '-partition_cyl_align', 'off', '-partition_offset', '16']
    return args unless uefi

    args + ['-append_partition', '2', ESP_GUID, File.join(dir, 'images', 'efiboot.img'),
            '-appended_part_as_gpt', '-iso_mbr_part_type', ISO_MBR_PART_TYPE]
  end
end
