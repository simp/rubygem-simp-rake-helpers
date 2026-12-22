# frozen_string_literal: true

require 'digest'
require 'facter'
require 'fileutils'
require 'simp/rake/build/media'
require 'spec_helper'
require 'tmpdir'

describe Simp::Rake::Build::Media do
  let(:files) { File.expand_path('files/treeinfo', __dir__) }

  describe '.read_treeinfo' do
    {
      'alma8' => { 'family' => 'AlmaLinux', 'version' => '8', 'arch' => 'x86_64' },
      'alma9' => { 'family' => 'AlmaLinux', 'version' => '9', 'arch' => 'x86_64' },
      'alma10' => { 'family' => 'AlmaLinux', 'version' => '10', 'arch' => 'x86_64' },
      'rocky9' => { 'family' => 'Rocky Linux', 'version' => '9.9', 'arch' => 'x86_64' },
      'stream9' => { 'family' => 'CentOS Stream', 'version' => '9', 'arch' => 'x86_64' },
      'centos7' => { 'family' => 'CentOS', 'version' => '7', 'arch' => 'x86_64' }
    }.each do |media, expected|
      it "reads #{media} media" do
        expect(described_class.read_treeinfo(File.join(files, media))).to eq expected
      end
    end

    it 'returns nils without a [general] section' do
      Dir.mktmpdir do |dir|
        file = File.join(dir, 'treeinfo')
        File.write(file, "[tree]\narch = x86_64\n")
        expect(described_class.read_treeinfo(file)).to eq('family' => nil, 'version' => nil, 'arch' => nil)
      end
    end
  end

  describe '.media_name' do
    {
      'Oracle Linux' => 'OracleLinux',
      'AlmaLinux' => 'AlmaLinux',
      'Red Hat Enterprise Linux' => 'RedHatEnterpriseLinux',
      'CentOS Stream' => 'CentOSStream'
    }.each do |family, name|
      it "names #{family} media #{name}" do
        expect(described_class.media_name(family)).to eq name
      end
    end

    it 'returns nil without a family' do
      expect(described_class.media_name(nil)).to be_nil
      expect(described_class.media_name(' ')).to be_nil
    end
  end

  describe '.media_version' do
    def media_dir(discinfo)
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, '.discinfo'), discinfo) if discinfo
        yield dir
      end
    end

    it 'takes the full release from .discinfo when .treeinfo has only the major version' do
      media_dir("1779608566.298802\nAlmaLinux 9.8\nx86_64\nALL\n") do |dir|
        expect(described_class.media_version(dir, '9')).to eq '9.8'
      end
    end

    it 'keeps a .treeinfo version that has a minor version' do
      media_dir("1779608566.298802\nOracle Linux 9.8.0\nx86_64\n") do |dir|
        expect(described_class.media_version(dir, '9.8.0')).to eq '9.8.0'
      end
    end

    it 'keeps the major version when .discinfo does not extend it' do
      media_dir("1779608566.298802\nCentOS Stream 9\nx86_64\n") do |dir|
        expect(described_class.media_version(dir, '9')).to eq '9'
      end
      media_dir("1779608566.298802\nAlmaLinux 10.1\nx86_64\n") do |dir|
        expect(described_class.media_version(dir, '9')).to eq '9'
      end
    end

    it 'keeps the major version without .discinfo' do
      media_dir(nil) do |dir|
        expect(described_class.media_version(dir, '9')).to eq '9'
      end
    end

    it 'returns nil without a version' do
      media_dir(nil) do |dir|
        expect(described_class.media_version(dir, nil)).to be_nil
      end
    end
  end

  describe '.iso_reader' do
    def host(*commands)
      allow(Facter::Core::Execution).to receive(:which) { |cmd| "/usr/bin/#{cmd}" if commands.include?(cmd) }
    end

    it 'prefers xorriso' do
      host('isoinfo', 'xorriso')
      expect(described_class.iso_reader).to eq 'xorriso'
    end

    it 'falls back to isoinfo' do
      host('isoinfo')
      expect(described_class.iso_reader).to eq 'isoinfo'
    end

    it 'fails when the host has neither' do
      host
      expect { described_class.iso_reader }.to raise_error(%r{Could not find xorriso or isoinfo})
    end
  end

  describe '.isoinfo_files' do
    it 'lists only the regular files' do
      listing = <<~LISTING.delete('|')

        Directory listing of /
        dr-xr-xr-x   1    0    0            2048 Dec 16 2026 [     18 02]  . |
        dr-xr-xr-x   1    0    0            2048 Dec 16 2026 [     18 02]  .. |
        -r--r--r--   1    0    0               2 Dec 16 2026 [     34 00]  EULA |
        dr-xr-xr-x   1    0    0            2048 Dec 16 2026 [     22 02]  empty |
        lr-xr-xr-x   1    0    0               0 Dec 16 2026 [     32 00]  link -> EULA

        Directory listing of /sp dir/
        -r--r--r--   1    0    0               2 Dec 16 2026 [1234567 00]  a -> [1 00]  b.rpm |
      LISTING

      expect(described_class.isoinfo_files(listing)).to eq ['/EULA', '/sp dir/a -> [1 00]  b.rpm']
    end
  end

  describe '.iso_treeinfo' do
    ['xorriso', 'isoinfo'].each do |reader|
      it "returns nil for a file that is not an ISO image, with #{reader}" do
        expect(described_class.iso_treeinfo(__FILE__, reader)).to be_nil
      end

      it "returns nil when #{reader} is not available" do
        expect(described_class.iso_treeinfo(__FILE__, "/nonexistent/#{reader}")).to be_nil
      end
    end

    iso_tools = ['xorriso', 'xorrisofs'].all? do |cmd|
      ENV.fetch('PATH', '').split(File::PATH_SEPARATOR).any? { |dir| File.executable?(File.join(dir, cmd)) }
    end

    it 'reads the .treeinfo of an ISO image', if: iso_tools do
      Dir.mktmpdir do |tmp|
        tree = File.join(tmp, 'tree')
        iso  = File.join(tmp, "it's a dvd.iso")
        FileUtils.mkdir_p(tree)
        FileUtils.cp(File.join(files, 'alma9'), File.join(tree, '.treeinfo'))
        system('xorrisofs', '-quiet', '-r', '-o', iso, tree, exception: true)

        expect(described_class.iso_treeinfo(iso))
          .to eq('family' => 'AlmaLinux', 'version' => '9', 'arch' => 'x86_64', 'repositories' => ['Minimal'])
      end
    end

    it 'returns nil for an ISO image whose .treeinfo cannot be parsed', if: iso_tools do
      Dir.mktmpdir do |tmp|
        tree = File.join(tmp, 'tree')
        iso  = File.join(tmp, 'dvd.iso')
        FileUtils.mkdir_p(tree)
        File.write(File.join(tree, '.treeinfo'), "[general]\nfamily = AlmaLinux\nthis line is not INI\n")
        system('xorrisofs', '-quiet', '-r', '-o', iso, tree, exception: true)

        expect(described_class.iso_treeinfo(iso)).to be_nil
      end
    end
  end

  describe '.iso_install_media?' do
    iso_tools = ['xorriso', 'xorrisofs'].all? do |cmd|
      ENV.fetch('PATH', '').split(File::PATH_SEPARATOR).any? { |dir| File.executable?(File.join(dir, cmd)) }
    end

    # Builds an ISO image holding `paths` (files) and yields its path
    def with_iso(paths)
      Dir.mktmpdir do |tmp|
        tree = File.join(tmp, 'tree')
        iso  = File.join(tmp, "it's a dvd.iso")
        paths.each do |path|
          FileUtils.mkdir_p(File.dirname(File.join(tree, path)))
          FileUtils.touch(File.join(tree, path))
        end
        system('xorrisofs', '-quiet', '-r', '-o', iso, tree, exception: true)
        yield iso
      end
    end

    it 'is false for a file that is not an ISO image' do
      expect(described_class.iso_install_media?(__FILE__, ['BaseOS'], 'xorriso')).to be false
    end

    it 'is true when every repository has repodata', if: iso_tools do
      with_iso(['BaseOS/repodata/repomd.xml', 'AppStream/repodata/repomd.xml']) do |iso|
        expect(described_class.iso_install_media?(iso, ['AppStream', 'BaseOS'])).to be true
      end
    end

    it 'is false when a repository is missing, as on a boot-only image', if: iso_tools do
      with_iso(['BaseOS/repodata/repomd.xml', 'images/install.img']) do |iso|
        expect(described_class.iso_install_media?(iso, ['AppStream', 'BaseOS'])).to be false
      end
    end

    it 'is false when the tree is the repository and has no repodata', if: iso_tools do
      with_iso(['BaseOS/repodata/repomd.xml']) do |iso|
        expect(described_class.iso_install_media?(iso, [])).to be false
      end
    end

    it 'recognizes media whose tree is the repository (EL7)', if: iso_tools do
      with_iso(['repodata/repomd.xml', 'Packages/a.rpm']) do |iso|
        File.write(File.join(File.dirname(iso), 'tree', '.treeinfo'), <<~TREEINFO)
          [general]
          family = Oracle Linux Server
          version = 7.9
          arch = x86_64
          variant = Server

          [variant-Server]
          repository = .
        TREEINFO
        system('xorrisofs', '-quiet', '-r', '-o', iso, File.join(File.dirname(iso), 'tree'), exception: true)

        info = described_class.iso_treeinfo(iso)
        expect(info).to eq('family' => 'Oracle Linux Server', 'version' => '7.9', 'arch' => 'x86_64', 'repositories' => [])
        expect(described_class.iso_install_media?(iso, info['repositories'])).to be true
      end
    end

    it 'is false for a boot-only image of media whose tree is the repository', if: iso_tools do
      with_iso(['images/install.img']) do |iso|
        expect(described_class.iso_install_media?(iso, [])).to be false
      end
    end

    it 'is false for an ISO that SIMP built', if: iso_tools do
      with_iso(['BaseOS/repodata/repomd.xml', 'SimpRepos/SIMP/repodata/repomd.xml']) do |iso|
        expect(described_class.iso_install_media?(iso, ['BaseOS'])).to be false
      end
    end
  end

  describe '.treeinfo_repositories' do
    it 'lists the repositories of a DVD with one directory per variant' do
      Dir.mktmpdir do |dir|
        file = File.join(dir, 'treeinfo')
        File.write(file, <<~TREEINFO)
          [general]
          variants = AppStream,BaseOS

          [variant-AppStream]
          repository = AppStream

          [variant-BaseOS]
          repository = BaseOS
        TREEINFO
        expect(described_class.treeinfo_repositories(file)).to eq ['AppStream', 'BaseOS']
      end
    end

    it('lists the repository of minimal media') do
      expect(described_class.treeinfo_repositories(File.join(files, 'alma9'))).to eq ['Minimal']
    end

    it('leaves out repositories that are the tree itself or outside it') do
      expect(described_class.treeinfo_repositories(File.join(files, 'rocky9'))).to eq []
    end

    it('returns nothing for media without variants') do
      expect(described_class.treeinfo_repositories(File.join(files, 'centos7'))).to eq []
    end
  end

  describe '.copy_reposync_repos' do
    def repo(*path)
      FileUtils.mkdir_p(File.join(*path, 'repodata'))
      FileUtils.touch(File.join(*path, 'repodata', 'repomd.xml'))
    end

    around :each do |example|
      Dir.mktmpdir do |tmp|
        @reposync = File.join(tmp, 'reposync')
        @tree = File.join(tmp, 'tree')
        FileUtils.mkdir_p(@tree)
        example.run
      end
    end

    it 'puts the vendor repositories at the top of a tree that has none' do
      repo(@reposync, 'AppStream')
      repo(@reposync, 'BaseOS')
      repo(@reposync, 'SimpRepos', 'epel')

      described_class.copy_reposync_repos(@reposync, @tree, ['AppStream', 'BaseOS'])

      expect(Dir.children(@tree)).to contain_exactly('AppStream', 'BaseOS', 'SimpRepos')
      expect(Dir.children(File.join(@tree, 'SimpRepos'))).to eq ['epel']
      expect(described_class.missing_repos(@tree, ['AppStream', 'BaseOS'])).to eq []
    end

    it 'replaces a repository the tree already has' do
      repo(@reposync, 'BaseOS')
      FileUtils.mkdir_p(File.join(@tree, 'BaseOS', 'Packages'))

      described_class.copy_reposync_repos(@reposync, @tree, [])

      expect(Dir.children(File.join(@tree, 'BaseOS'))).to eq ['repodata']
    end

    it 'keeps other repositories when it replaces SimpRepos' do
      repo(@reposync, 'Extras')
      repo(@reposync, 'SimpRepos', 'epel')

      described_class.copy_reposync_repos(@reposync, @tree, [])

      expect(Dir.children(File.join(@tree, 'SimpRepos'))).to contain_exactly('Extras', 'epel')
    end
  end

  describe '.missing_repos' do
    it 'names the repositories without repodata' do
      Dir.mktmpdir do |tree|
        FileUtils.mkdir_p(File.join(tree, 'BaseOS', 'repodata'))
        FileUtils.touch(File.join(tree, 'BaseOS', 'repodata', 'repomd.xml'))

        expect(described_class.missing_repos(tree, ['AppStream', 'BaseOS'])).to eq ['AppStream']
      end
    end
  end

  describe '.missing_repos_error' do
    it 'says where to add a repository missing from the reposync directory' do
      message = described_class.missing_repos_error('/iso', ['Minimal'], '/yum_data/reposync')

      expect(message).to include("'/iso' has no package repository for Minimal.")
      expect(message).to include("Add '/yum_data/reposync/Minimal', or build from install media")
    end

    it 'names every missing repository' do
      message = described_class.missing_repos_error('/iso', ['AppStream', 'BaseOS'], '/yum_data/reposync')

      expect(message).to include("Add '/yum_data/reposync/AppStream' and '/yum_data/reposync/BaseOS',")
    end

    it 'points at the install media when no reposync directory was used' do
      message = described_class.missing_repos_error('/iso', ['BaseOS'])

      expect(message).to include('has no package repository for BaseOS.')
      expect(message).to include('Check that the install media was unpacked completely.')
    end
  end

  describe '.baseos' do
    ['Red Hat Enterprise Linux', 'AlmaLinux', 'Rocky Linux', 'CentOS', 'CentOS Stream', 'Oracle Linux Server'].each do |family|
      it("maps #{family} to RedHat") { expect(described_class.baseos(family)).to eq 'RedHat' }
    end

    it('returns nil for Fedora') { expect(described_class.baseos('Fedora')).to be_nil }
    it('returns nil for no family') { expect(described_class.baseos(nil)).to be_nil }
  end

  describe '.iso_label' do
    it('keeps a release version') { expect(described_class.iso_label('7.0.0-1.el9')).to eq 'SIMP-7.0.0-1.el9' }

    it 'replaces the tilde of a pre-release version, which udev escapes' do
      expect(described_class.iso_label('7.0.0~alpha.3-1.el9')).to eq 'SIMP-7.0.0-alpha.3-1.el9'
    end

    it('fits ISO 9660') { expect(described_class.iso_label('7' * 40).length).to eq 32 }
  end

  describe '.fill_menu_labels' do
    it 'fills in every menu that has the placeholder, and returns only those' do
      Dir.mktmpdir do |dir|
        menus = {
          'isolinux/isolinux.cfg' => "append inst.ks=hd:LABEL=@SIMP_ISO_LABEL@:/a\nappend inst.ks=hd:LABEL=@SIMP_ISO_LABEL@:/b\n",
          'EFI/BOOT/grub.cfg' => "linuxefi inst.ks=cdrom:/a\n"
        }
        menus.each do |menu, content|
          FileUtils.mkdir_p(File.join(dir, File.dirname(menu)))
          File.write(File.join(dir, menu), content)
        end

        expect(described_class.fill_menu_labels(dir, 'SIMP-7')).to eq ['isolinux/isolinux.cfg']
        expect(File.read(File.join(dir, 'isolinux/isolinux.cfg'))).to eq "append inst.ks=hd:LABEL=SIMP-7:/a\nappend inst.ks=hd:LABEL=SIMP-7:/b\n"
        expect(File.read(File.join(dir, 'EFI/BOOT/grub.cfg'))).to eq menus['EFI/BOOT/grub.cfg']
      end
    end
  end

  describe '.usb_boot_tarball?' do
    def tarball(menus)
      Dir.mktmpdir do |dir|
        menus.each do |menu, content|
          FileUtils.mkdir_p(File.join(dir, 'overlay', File.dirname(menu)))
          File.write(File.join(dir, 'overlay', menu), content)
        end
        file = File.join(dir, 'overlay.tar.gz')
        system('tar', '-C', File.join(dir, 'overlay'), '-czf', file, '.', exception: true)
        yield file
      end
    end

    ['isolinux/isolinux.cfg', 'EFI/BOOT/grub.cfg', 'boot/grub2/grub.cfg'].each do |menu|
      it "is true when only #{menu} has the placeholder" do
        tarball(menu => 'hd:LABEL=@SIMP_ISO_LABEL@', 'ks/min.cfg' => '') { |file| expect(described_class.usb_boot_tarball?(file)).to be true }
      end
    end

    it 'is false when no menu has the placeholder' do
      tarball('EFI/BOOT/grub.cfg' => 'cdrom', 'ks/min.cfg' => '@SIMP_ISO_LABEL@') { |file| expect(described_class.usb_boot_tarball?(file)).to be false }
    end
  end

  describe '.iso_command' do
    around(:each) do |example|
      Dir.mktmpdir do |dir|
        @dir = dir
        example.run
      end
    end

    before(:each) do
      stub_const("#{described_class}::ISOHYBRID_MBR", File.join(@dir, 'isohdpfx.bin'))
      stub_const("#{described_class}::GRUB2_HYBRID_MBR", File.join(@dir, 'boot_hybrid.img'))
    end

    def host(*commands)
      allow(Facter::Core::Execution).to receive(:which) { |cmd| "/usr/bin/#{cmd}" if commands.include?(cmd) }
    end

    def files(*paths)
      paths.each do |path|
        FileUtils.mkdir_p(File.join(@dir, File.dirname(path)))
        FileUtils.touch(File.join(@dir, path))
      end
    end

    it 'prefers xorrisofs' do
      host('mkisofs', 'xorrisofs')
      files('isolinux/isolinux.bin')
      expect(described_class.iso_command(@dir, false)).to eq 'xorrisofs'
    end

    it 'fails without either command' do
      host
      expect { described_class.iso_command(@dir, false) }.to raise_error(%r{Could not find xorrisofs or mkisofs})
    end

    it 'accepts mkisofs for a DVD-only ISO with isolinux' do
      host('mkisofs')
      files('isolinux/isolinux.bin', 'images/efiboot.img')
      expect(described_class.iso_command(@dir, false)).to eq 'mkisofs'
    end

    it 'needs xorrisofs for a DVD-only ISO with GRUB2 (EL10)' do
      host('mkisofs')
      files('images/eltorito.img', 'images/efiboot.img')
      expect { described_class.iso_command(@dir, false) }.to raise_error(%r{xorrisofs to boot with GRUB2})
    end

    it 'does not need the USB tools for a DVD-only ISO' do
      host('xorrisofs')
      files('images/eltorito.img', 'images/efiboot.img')
      expect(described_class.iso_command(@dir, false)).to eq 'xorrisofs'
    end

    {
      'isolinux/isolinux.bin' => ['isohdpfx.bin', 'syslinux'],
      'images/eltorito.img' => ['boot_hybrid.img', 'grub2-pc-modules']
    }.each do |bios_image, (boot_code, package)|
      context "with USB boot and #{bios_image}" do
        before(:each) { files(bios_image, 'images/efiboot.img') }

        it 'accepts a host with everything' do
          host('xorrisofs', 'mcopy')
          files(boot_code)
          expect(described_class.iso_command(@dir, true)).to eq 'xorrisofs'
        end

        it 'needs xorrisofs' do
          host('mkisofs', 'mcopy')
          files(boot_code)
          expect { described_class.iso_command(@dir, true) }.to raise_error(%r{xorrisofs to boot from USB})
        end

        it "needs the boot code from #{package}" do
          host('xorrisofs', 'mcopy')
          expect { described_class.iso_command(@dir, true) }.to raise_error(%r{#{boot_code}.*install #{package}\.})
        end

        it 'needs mcopy' do
          host('xorrisofs')
          files(boot_code)
          expect { described_class.iso_command(@dir, true) }.to raise_error(%r{install mtools})
        end
      end
    end
  end

  describe '.copy_menu_to_efiboot' do
    around(:each) do |example|
      Dir.mktmpdir do |dir|
        @dir = dir
        FileUtils.mkdir_p([File.join(dir, 'images'), File.join(dir, 'EFI', 'BOOT')])
        File.write(File.join(dir, 'EFI/BOOT/grub.cfg'), "SIMP menu\n")
        example.run
      end
    end

    let(:image) { File.join(@dir, 'images', 'efiboot.img') }

    it 'does nothing without a UEFI boot image' do
      expect(described_class).not_to receive(:system)
      described_class.copy_menu_to_efiboot(@dir)
    end

    it 'fails clearly when the menu cannot be copied' do
      FileUtils.touch(image)
      allow(described_class).to receive(:system).and_return(nil)
      expect { described_class.copy_menu_to_efiboot(@dir) }.to raise_error(%r{Is mtools installed})
    end

    it 'skips the size check that fails for the EL8 image with the EL8 mtools' do
      FileUtils.touch(image)
      expect(described_class).to receive(:system).with({ 'MTOOLS_SKIP_CHECK' => '1' }, 'mcopy', any_args).and_return(true)
      described_class.copy_menu_to_efiboot(@dir)
    end

    mtools = ['mformat', 'mmd', 'mcopy', 'mtype'].all? { |cmd| system("command -v #{cmd} > /dev/null 2>&1") }

    it 'replaces the menu in the image', skip: (mtools ? false : 'needs mtools') do
      File.write(image, '')
      File.truncate(image, 1_474_560)
      vendor = File.join(@dir, 'vendor.cfg')
      File.write(vendor, "vendor menu\n")
      system('mformat', '-i', image, '-f', '1440', '::', exception: true)
      system('mmd', '-i', image, '::/EFI', '::/EFI/BOOT', exception: true)
      system('mcopy', '-i', image, vendor, '::/EFI/BOOT/grub.cfg', exception: true)

      File.write(File.join(@dir, '.treeinfo'), "[checksums]\nimages/efiboot.img = sha256:#{Digest::SHA256.file(image).hexdigest}\n")

      described_class.copy_menu_to_efiboot(@dir)
      expect(IO.popen(['mtype', '-i', image, '::/EFI/BOOT/grub.cfg'], &:read)).to eq "SIMP menu\n"
      expect(File.read(File.join(@dir, '.treeinfo'))).to eq "[checksums]\nimages/efiboot.img = sha256:#{Digest::SHA256.file(image).hexdigest}\n"
    end
  end

  describe '.link_duplicate_boot_files' do
    around(:each) do |example|
      Dir.mktmpdir do |dir|
        @dir = dir
        FileUtils.mkdir_p([File.join(dir, 'images', 'pxeboot'), File.join(dir, 'isolinux')])
        example.run
      end
    end

    let(:pxeboot) { File.join(@dir, 'images', 'pxeboot', 'initrd.img') }
    let(:isolinux) { File.join(@dir, 'isolinux', 'initrd.img') }

    it 'links identical files' do
      [pxeboot, isolinux].each { |f| File.write(f, 'initrd') }
      described_class.link_duplicate_boot_files(@dir)
      expect(File.identical?(pxeboot, isolinux)).to be true
      expect(File.read(isolinux)).to eq 'initrd'
      expect { described_class.link_duplicate_boot_files(@dir) }.not_to raise_error
    end

    it 'keeps files that differ' do
      File.write(pxeboot, 'initrd 1')
      File.write(isolinux, 'initrd 2')
      described_class.link_duplicate_boot_files(@dir)
      expect(File.read(isolinux)).to eq 'initrd 2'
    end

    it 'does nothing on media without isolinux copies' do
      File.write(pxeboot, 'initrd')
      described_class.link_duplicate_boot_files(@dir)
      expect(File.exist?(isolinux)).to be false
    end

    it 'makes an ISO that holds the data once', skip: (system('command -v xorrisofs > /dev/null 2>&1') ? false : 'needs xorrisofs') do
      [pxeboot, isolinux].each { |f| File.write(f, 'x' * 4_000_000) }
      described_class.link_duplicate_boot_files(@dir)
      Dir.mktmpdir do |out|
        iso = File.join(out, 'test.iso')
        system('xorrisofs', '-quiet', '-J', '-r', '-o', iso, @dir, exception: true, err: File::NULL)
        expect(File.size(iso)).to be < 6_000_000
      end
    end
  end

  describe '.update_treeinfo_checksum' do
    around(:each) do |example|
      Dir.mktmpdir do |dir|
        @dir = dir
        FileUtils.mkdir_p(File.join(dir, 'images'))
        File.write(File.join(dir, 'images/efiboot.img'), 'new contents')
        example.run
      end
    end

    let(:treeinfo) { File.join(@dir, '.treeinfo') }
    let(:rest) { "images/install.img = sha256:#{'b' * 64}\n\n[images-x86_64]\nefiboot.img = images/efiboot.img\n" }

    it 'updates the checksum of that file only' do
      File.write(treeinfo, "[checksums]\nimages/efiboot.img = sha256:#{'a' * 64}\n#{rest}")
      described_class.update_treeinfo_checksum(@dir, 'images/efiboot.img')
      expect(File.read(treeinfo)).to eq "[checksums]\nimages/efiboot.img = sha256:#{Digest::SHA256.hexdigest('new contents')}\n#{rest}"
    end

    it 'leaves a .treeinfo that does not list the file alone' do
      File.write(treeinfo, "[checksums]\n#{rest}")
      described_class.update_treeinfo_checksum(@dir, 'images/efiboot.img')
      expect(File.read(treeinfo)).to eq "[checksums]\n#{rest}"
    end

    it 'does nothing without a .treeinfo' do
      described_class.update_treeinfo_checksum(@dir, 'images/efiboot.img')
      expect(File).not_to exist(treeinfo)
    end
  end

  describe '.mkisofs_args' do
    def tree(*boot_files)
      Dir.mktmpdir do |dir|
        boot_files.each do |f|
          FileUtils.mkdir_p(File.join(dir, File.dirname(f)))
          FileUtils.touch(File.join(dir, f))
        end
        yield dir
      end
    end

    let(:bios) { ['-b', 'isolinux/isolinux.bin', '-boot-load-size', '4', '-boot-info-table', '-no-emul-boot'] }
    let(:uefi) { ['-e', 'images/efiboot.img', '-no-emul-boot'] }

    it 'boots BIOS and UEFI when both images exist (EL8/EL9 media)' do
      tree('isolinux/isolinux.bin', 'images/efiboot.img') do |dir|
        args = described_class.mkisofs_args(dir, 'SIMP-7.0.0', 'out.iso')
        expect(args.each_cons(bios.size)).to include(bios)
        expect(args.each_cons(uefi.size + 1)).to include(['-eltorito-alt-boot'] + uefi)
        expect(args.each_cons(2)).to include(['-V', 'SIMP-7.0.0'], ['-m', File.join(dir, 'lost+found')], ['-o', 'out.iso'])
        expect(args.last).to eq dir
      end
    end

    it 'makes root own the files without options that the EL8 xorrisofs lacks' do
      tree('isolinux/isolinux.bin') do |dir|
        args = described_class.mkisofs_args(dir, 'SIMP-7.0.0', 'out.iso')
        expect(args).to include('-r')
        expect(args).not_to include('-uid', '-gid')
      end
    end

    it 'is not USB bootable unless asked' do
      tree('isolinux/isolinux.bin', 'images/efiboot.img') do |dir|
        expect(described_class.mkisofs_args(dir, 'SIMP-7.0.0', 'out.iso').grep(%r{isohybrid})).to be_empty
      end
    end

    it 'adds BIOS and UEFI partitions for USB, the UEFI one after its boot image' do
      tree('isolinux/isolinux.bin', 'images/efiboot.img', 'mbr.bin') do |dir|
        mbr = File.join(dir, 'mbr.bin')
        args = described_class.mkisofs_args(dir, 'SIMP-7.0.0', 'out.iso', isohybrid_mbr: mbr)
        expect(args.each_cons(2)).to include(['-isohybrid-mbr', mbr])
        expect(args.each_cons(uefi.size + 1)).to include(uefi + ['-isohybrid-gpt-basdat'])
      end
    end

    it 'fails clearly when the USB boot code is missing' do
      tree('isolinux/isolinux.bin') do |dir|
        expect { described_class.mkisofs_args(dir, 'SIMP-7.0.0', 'out.iso', isohybrid_mbr: File.join(dir, 'none')) }
          .to raise_error(%r{install syslinux})
      end
    end

    it 'boots UEFI alone without an alternate boot entry' do
      tree('images/efiboot.img') do |dir|
        args = described_class.mkisofs_args(dir, 'SIMP-7.0.0', 'out.iso')
        expect(args).not_to include('-b', '-eltorito-alt-boot')
        expect(args.each_cons(uefi.size)).to include(uefi)
      end
    end

    it 'fails clearly with no boot image' do
      tree('images/install.img') do |dir|
        expect { described_class.mkisofs_args(dir, 'SIMP-7.0.0', 'out.iso') }.to raise_error(%r{none of isolinux/isolinux.bin or images/eltorito.img})
      end
    end

    context 'with EL10 media, which boot BIOS with GRUB2 from images/eltorito.img' do
      let(:grub2_bios) { ['-b', 'images/eltorito.img', '-no-emul-boot', '-boot-load-size', '4', '-boot-info-table', '--grub2-boot-info'] }

      it 'boots BIOS and UEFI from the images, as DVD only' do
        tree('images/eltorito.img', 'images/efiboot.img') do |dir|
          args = described_class.mkisofs_args(dir, 'SIMP-7.0.0', 'out.iso')
          expect(args.each_cons(grub2_bios.size)).to include(grub2_bios)
          expect(args.each_cons(uefi.size + 1)).to include(['-eltorito-alt-boot'] + uefi)
          expect(args).not_to include('--grub2-mbr', '-append_partition', '-isohybrid-gpt-basdat')
          expect(args.last).to eq dir
        end
      end

      it 'boots BIOS alone without an alternate boot entry' do
        tree('images/eltorito.img') do |dir|
          args = described_class.mkisofs_args(dir, 'SIMP-7.0.0', 'out.iso')
          expect(args.each_cons(grub2_bios.size)).to include(grub2_bios)
          expect(args).not_to include('-eltorito-alt-boot', '-e')
        end
      end

      it 'prefers isolinux when the media have both' do
        tree('isolinux/isolinux.bin', 'images/eltorito.img') do |dir|
          expect(described_class.mkisofs_args(dir, 'SIMP-7.0.0', 'out.iso')).not_to include('images/eltorito.img')
        end
      end

      it 'boots from USB with GRUB2 boot code and an appended EFI partition, in the layout of the vendor media' do
        tree('images/eltorito.img', 'images/efiboot.img', 'mbr.bin') do |dir|
          mbr = File.join(dir, 'mbr.bin')
          args = described_class.mkisofs_args(dir, 'SIMP-7.0.0', 'out.iso', isohybrid_mbr: '/none', grub2_mbr: mbr)
          layout = ['--grub2-mbr', mbr, '--protective-msdos-label', '-partition_cyl_align', 'off', '-partition_offset', '16',
                    '-append_partition', '2', '28732ac11ff8d211ba4b00a0c93ec93b', File.join(dir, 'images', 'efiboot.img'),
                    '-appended_part_as_gpt', '-iso_mbr_part_type', 'a2a0d0ebe5b9334487c068b6b72699c7']
          efi = ['-eltorito-alt-boot', '-e', '--interval:appended_partition_2:all::', '-no-emul-boot']
          expect(args.each_cons(layout.size)).to include(layout)
          expect(args.each_cons(grub2_bios.size + efi.size)).to include(grub2_bios + efi)
          expect(args).not_to include('-isohybrid-mbr', '-isohybrid-gpt-basdat')
        end
      end

      it 'boots BIOS from USB without a partition for UEFI when there is no EFI image' do
        tree('images/eltorito.img', 'mbr.bin') do |dir|
          args = described_class.mkisofs_args(dir, 'SIMP-7.0.0', 'out.iso', grub2_mbr: File.join(dir, 'mbr.bin'))
          expect(args).to include('--grub2-mbr', '-partition_offset')
          expect(args).not_to include('-append_partition', '-appended_part_as_gpt')
        end
      end

      it 'is not USB bootable with only the syslinux boot code' do
        tree('images/eltorito.img', 'images/efiboot.img', 'mbr.bin') do |dir|
          args = described_class.mkisofs_args(dir, 'SIMP-7.0.0', 'out.iso', isohybrid_mbr: File.join(dir, 'mbr.bin'))
          expect(args).not_to include('--grub2-mbr', '-isohybrid-mbr', '-append_partition')
        end
      end

      it 'fails clearly when the USB boot code is missing' do
        tree('images/eltorito.img', 'images/efiboot.img') do |dir|
          expect { described_class.mkisofs_args(dir, 'SIMP-7.0.0', 'out.iso', grub2_mbr: File.join(dir, 'none')) }
            .to raise_error(%r{install grub2-pc-modules})
        end
      end
    end
  end

  describe '.check_overlay' do
    def overlay(*dirs)
      Dir.mktmpdir do |dir|
        dirs.each { |d| FileUtils.mkdir_p(File.join(dir, d)) }
        yield dir
      end
    end

    ['isolinux', 'boot/grub2', 'EFI/BOOT'].each do |menu_dir|
      it "accepts an overlay with ks and #{menu_dir}" do
        overlay('ks', menu_dir) { |dir| expect { described_class.check_overlay(dir) }.not_to raise_error }
      end
    end

    it 'accepts an EL10 overlay with both GRUB2 menus' do
      overlay('ks', 'boot/grub2', 'EFI/BOOT') { |dir| expect { described_class.check_overlay(dir) }.not_to raise_error }
    end

    it 'fails without ks' do
      overlay('isolinux') { |dir| expect { described_class.check_overlay(dir) }.to raise_error(%r{Unable to find directory '#{dir}/ks'}) }
    end

    it 'fails without a boot menu directory' do
      overlay('ks', 'images') { |dir| expect { described_class.check_overlay(dir) }.to raise_error(%r{boot menu directory.*isolinux, boot/grub2, EFI/BOOT}) }
    end
  end
end
