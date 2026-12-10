# frozen_string_literal: true

module Simp; end
module Simp::Rake; end
module Simp::Rake::Build; end

# Helpers for identifying vendor install media and building ISOs from them
module Simp::Rake::Build::Media
  # `.treeinfo` families that SIMP builds as `RedHat`
  RHEL_FAMILIES = %r{\A(Red Hat|RHEL|CentOS|AlmaLinux|Rocky|Oracle|Scientific)}i.freeze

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

  # Returns the arguments for `xorrisofs` (or `mkisofs`) to make a bootable
  # ISO of `dir`, booting with whichever El Torito images `dir` has:
  # `isolinux/isolinux.bin` for BIOS and `images/efiboot.img` for UEFI.
  def self.mkisofs_args(dir, label, output)
    bios = File.exist?(File.join(dir, 'isolinux', 'isolinux.bin'))
    uefi = File.exist?(File.join(dir, 'images', 'efiboot.img'))

    unless bios || uefi
      raise("Error: '#{dir}' has neither isolinux/isolinux.bin (BIOS) nor images/efiboot.img (UEFI) to boot from")
    end

    args = ['-A', label, '-V', label, '-volset', label,
            '-uid', '0', '-gid', '0', '-J', '-joliet-long', '-r', '-v',
            '-c', 'boot.cat']
    args += ['-b', 'isolinux/isolinux.bin', '-boot-load-size', '4', '-boot-info-table', '-no-emul-boot'] if bios
    args << '-eltorito-alt-boot' if bios && uefi
    args += ['-e', 'images/efiboot.img', '-no-emul-boot'] if uefi
    # A full path: xorrisofs doesn't match 'lost+found' as a bare name
    args + ['-m', 'TRANS.TBL', '-m', File.join(dir, 'lost+found'), '-o', output, dir]
  end
end
