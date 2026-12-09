# frozen_string_literal: true

require 'fileutils'
require 'parallel'
require 'rake'
require 'simp/rake/build/tar'
require 'simp/rpm'
require 'spec_helper'
require 'tmpdir'

describe Simp::Rake::Build::Tar do
  let(:fixtures_dir) { File.expand_path('../../files', File.dirname(__FILE__)) }
  let(:rpm_file) { File.join(fixtures_dir, 'testpackage-1-0.noarch.rpm') }
  let(:gpgkeys_rpm_file) { File.join(fixtures_dir, 'simp-gpgkeys-1-0.noarch.rpm') }

  around :each do |example|
    saved_application = Rake.application
    Rake.application = Rake::Application.new
    # The build classes read the version from a spec file, which needs a dist
    # that a host without RPM-based packaging does not have
    saved_dist = ENV.fetch('SIMP_RPM_dist', nil)
    ENV['SIMP_RPM_dist'] = '.el9'

    Dir.mktmpdir do |base_dir|
      @base_dir = base_dir
      FileUtils.cp_r(File.join(fixtures_dir, 'simp_build', 'src'), base_dir)
      example.run
    end
  ensure
    Rake.application = saved_application
    ENV['SIMP_RPM_dist'] = saved_dist
  end

  describe 'tar:build' do
    let(:tar) { described_class.new(@base_dir) }
    # `tar:prep` builds in the distribution's directory
    let(:build_dir) { tar.instance_variable_get(:@distro_build_dir) }
    let!(:pkg_build_calls) { stub_task('pkg:build') }
    let!(:pkg_checksig_calls) { stub_task('pkg:checksig') }

    before :each do
      tar.instance_variable_set(:@target_dists, ['RedHat'])
      tar.instance_variable_set(:@dvd_dir, File.join(@base_dir, 'DVD_Overlay'))
      allow(tar).to receive(:get_cpu_limit).and_return(1)
      $tarball_tgt = File.join(@base_dir, 'DVD_Overlay', 'SIMP.tar.gz')

      FileUtils.mkdir_p(tar.instance_variable_get(:@dvd_src))
      FileUtils.mkdir_p(File.join(build_dir, 'GPGKEYS'))
      FileUtils.touch(File.join(build_dir, 'GPGKEYS', 'RPM-GPG-KEY-test'))
      FileUtils.mkdir_p(File.join(build_dir, 'SIMP', 'RPMS', 'noarch'))
      FileUtils.cp(rpm_file, File.join(build_dir, 'SIMP', 'RPMS', 'noarch'))
    end

    after :each do
      $tarball_tgt = nil
    end

    # Stands in for a task defined outside of this class and records its calls
    def stub_task(name)
      calls = []
      Rake::Task.define_task(name) { |_t, args| calls << args.to_a }
      calls
    end

    def run_build(docs = 'false')
      Dir.chdir(@base_dir) do
        Rake::Task['tar:build'].invoke('dev', docs)
      end

      `tar -tzf #{$tarball_tgt}`.lines.map(&:chomp)
    end

    context 'with SIMP_BUILD_reposync_only=yes' do
      let(:reposync_dir) { File.join(build_dir, 'yum_data', 'reposync', 'SimpRepos', 'SIMP', 'Packages') }
      # The fixture RPM is version 1, so `tar:validate` wants the list for
      # SIMP releases before 6.4.0
      let(:required_rpms) do
        ['rubygem-simp-cli', 'simp', 'simp-gpgkeys', 'simp-utils', 'simp-vendored-r10k', 'simp-rsync']
      end

      around :each do |example|
        saved = ENV.fetch('SIMP_BUILD_reposync_only', nil)
        saved_version = ENV.fetch('SIMP_BUILD_version', nil)
        ENV['SIMP_BUILD_reposync_only'] = 'yes'
        example.run
      ensure
        ENV['SIMP_BUILD_reposync_only'] = saved
        ENV['SIMP_BUILD_version'] = saved_version
      end

      before :each do
        FileUtils.mkdir_p(reposync_dir)
        required_rpms.each { |name| FileUtils.cp(rpm_file, File.join(reposync_dir, "#{name}-1-0.noarch.rpm")) }
        FileUtils.cp(gpgkeys_rpm_file, reposync_dir)
        # A checkout left by an earlier build from source
        FileUtils.mkdir_p(File.join(@base_dir, 'src', 'assets', 'gpgkeys', 'GPGKEYS'))
        FileUtils.touch(File.join(@base_dir, 'src', 'assets', 'gpgkeys', 'GPGKEYS', 'RPM-GPG-KEY-checkout'))
        FileUtils.touch(File.join(tar.instance_variable_get(:@dvd_src), 'RPM-GPG-KEY-SIMP-Dev'))
        FileUtils.mkdir_p(File.join(tar.instance_variable_get(:@dvd_src), 'ks'))
        FileUtils.touch(File.join(tar.instance_variable_get(:@dvd_src), 'ks', 'auto.cfg'))
      end

      it 'does not build or check RPMs' do
        run_build

        expect(pkg_build_calls).to be_empty
        expect(pkg_checksig_calls).to be_empty
      end

      it 'packs the ISO files and GPG keys without RPMs or a development key' do
        contents = run_build

        expect(contents).to include('./ks/auto.cfg')
        expect(contents).to include('./SIMP/GPGKEYS/RPM-GPG-KEY-test')
        expect(contents.grep(%r{\.rpm$})).to be_empty
        expect(contents).not_to include('./RPM-GPG-KEY-SIMP-Dev')
      end

      it 'takes the GPG keys from the simp-gpgkeys RPM in the reposync directory' do
        contents = run_build

        expect(contents).to include('./SIMP/GPGKEYS/RPM-GPG-KEY-fixture-1', './SIMP/GPGKEYS/RPM-GPG-KEY-fixture-2')
        expect(contents).not_to include('./SIMP/GPGKEYS/RPM-GPG-KEY-checkout')
      end

      it 'fails when the simp-gpgkeys RPM holds no GPG keys' do
        FileUtils.cp(rpm_file, File.join(reposync_dir, 'simp-gpgkeys-1-0.noarch.rpm'))

        expect { run_build }.to raise_error(RuntimeError, %r{Could not find any GPG keys in .*simp-gpgkeys-1-0\.noarch\.rpm})
      end

      it 'leaves a key of the same name in the build directory unchanged' do
        build_key = File.join(build_dir, 'GPGKEYS', 'RPM-GPG-KEY-fixture-1')
        File.write(build_key, 'from the build directory')

        run_build

        expect(File.read(build_key)).to eq('from the build directory')
      end

      it 'reports the failure when the simp-gpgkeys RPM cannot be unpacked' do
        Dir.mktmpdir do |bin_dir|
          File.write(File.join(bin_dir, 'rpm2cpio'), "#!/bin/sh\necho 'rpm2cpio is broken' >&2\nexit 1\n")
          FileUtils.chmod(0o755, File.join(bin_dir, 'rpm2cpio'))
          saved_path = ENV.fetch('PATH')
          ENV['PATH'] = "#{bin_dir}:#{saved_path}"

          expect { run_build }.to raise_error(RuntimeError, %r{Could not unpack .*simp-gpgkeys-1-0\.noarch\.rpm:\nrpm2cpio is broken})
        ensure
          ENV['PATH'] = saved_path
        end
      end

      it 'reports the failure when the simp-doc RPM cannot be unpacked' do
        FileUtils.cp(rpm_file, File.join(reposync_dir, 'simp-doc-1-0.noarch.rpm'))
        # Lets the simp-gpgkeys RPM through and fails on the simp-doc RPM
        real_rpm2cpio = ENV.fetch('PATH').split(File::PATH_SEPARATOR).map { |d| File.join(d, 'rpm2cpio') }.find { |f| File.executable?(f) }

        Dir.mktmpdir do |bin_dir|
          File.write(File.join(bin_dir, 'rpm2cpio'), <<~SCRIPT)
            #!/bin/sh
            case "$1" in *simp-doc*) echo 'rpm2cpio is broken' >&2; exit 1;; esac
            exec #{real_rpm2cpio} "$@"
          SCRIPT
          FileUtils.chmod(0o755, File.join(bin_dir, 'rpm2cpio'))
          saved_path = ENV.fetch('PATH')
          ENV['PATH'] = "#{bin_dir}:#{saved_path}"

          expect { run_build('true') }.to raise_error(RuntimeError, %r{Could not unpack .*simp-doc-1-0\.noarch\.rpm:\nrpm2cpio is broken})
        ensure
          ENV['PATH'] = saved_path
        end
      end

      it 'fails when the simp-doc RPM holds no PDFs' do
        FileUtils.cp(rpm_file, File.join(reposync_dir, 'simp-doc-1-0.noarch.rpm'))

        expect { run_build('true') }.to raise_error(StandardError, %r{Could not find any PDFs in the simp-doc RPM})
      end

      it 'fails when the DVD directory has no kickstarts' do
        FileUtils.rm_r(File.join(tar.instance_variable_get(:@dvd_src), 'ks'))

        expect { run_build }.to raise_error(RuntimeError, %r{Unable to find directory '.*/ks'})
      end

      context 'with several versions of a package in the reposync directory' do
        # The fixture RPMs are all version 1, so the versions are given here
        def stub_rpm_version(file, version)
          allow(Simp::RPM).to receive(:new).with(file).and_return(instance_double(Simp::RPM, full_version: version))
        end

        before :each do
          allow(Simp::RPM).to receive(:new).and_call_original
        end

        it 'takes the version from the newest simp RPM, not the one downloaded last' do
          older = File.join(reposync_dir, 'simp-0.9-0.noarch.rpm')
          newer = File.join(reposync_dir, 'simp-0.10-0.noarch.rpm')
          FileUtils.rm(File.join(reposync_dir, 'simp-1-0.noarch.rpm'))
          FileUtils.cp(rpm_file, newer)
          FileUtils.cp(rpm_file, older)
          FileUtils.touch(older, mtime: Time.now + 60)
          stub_rpm_version(older, '0.9-0')
          stub_rpm_version(newer, '0.10-0')
          ENV['SIMP_BUILD_version'] = nil

          run_build

          expect(ENV.fetch('SIMP_BUILD_version')).to eq('0.10-0')
        end

        it 'takes the GPG keys from the newest simp-gpgkeys RPM' do
          # Holds no keys, so the build fails if this one is picked
          older = File.join(reposync_dir, 'simp-gpgkeys-0.9-0.noarch.rpm')
          FileUtils.cp(rpm_file, older)
          stub_rpm_version(older, '0.9-0')

          expect(run_build).to include('./SIMP/GPGKEYS/RPM-GPG-KEY-fixture-1')
        end
      end

      it 'does not count a source RPM as a required package' do
        FileUtils.mv(File.join(reposync_dir, 'simp-utils-1-0.noarch.rpm'), File.join(reposync_dir, 'simp-utils-1-0.src.rpm'))

        expect { run_build }.to raise_error(RuntimeError, %r{reposync directory:\n  \* simp-utils$})
      end

      it 'does not take the PDFs from a checkout left by an earlier build' do
        FileUtils.mkdir_p(File.join(@base_dir, 'src', 'doc', 'pdf'))
        FileUtils.touch(File.join(@base_dir, 'src', 'doc', 'pdf', 'SIMP-checkout.pdf'))

        expect { run_build('true') }.to raise_error(StandardError, %r{Could not find simp-doc\*\.rpm in the reposync directory})
      end

      it 'fails when the reposync directory lacks a required package' do
        FileUtils.rm(File.join(reposync_dir, 'simp-utils-1-0.noarch.rpm'))

        expect { run_build }.to raise_error(RuntimeError, %r{reposync directory:\n  \* simp-utils$})
      end
    end

    context 'without SIMP_BUILD_reposync_only' do
      before :each do
        allow(Rake::Task['tar:validate']).to receive(:invoke)
      end

      it 'takes the version from the simp RPM built last' do
        rpms_dir = File.join(build_dir, 'SIMP', 'RPMS', 'noarch')
        stale = File.join(rpms_dir, 'simp-2-0.noarch.rpm')
        built = File.join(rpms_dir, 'simp-1-0.noarch.rpm')
        FileUtils.cp(rpm_file, stale)
        FileUtils.cp(rpm_file, built)
        FileUtils.touch(stale, mtime: Time.now - 60)
        allow(Simp::RPM).to receive(:new).and_call_original
        allow(Simp::RPM).to receive(:new).with(stale).and_return(instance_double(Simp::RPM, full_version: '2-0'))
        saved_version = ENV.fetch('SIMP_BUILD_version', nil)
        Rake::Task['tar:prep'].invoke

        expect(tar.get_simp_version).to eq('1-0')
      ensure
        ENV['SIMP_BUILD_version'] = saved_version
      end

      it 'builds and checks the RPMs first' do
        run_build

        expect(pkg_build_calls).to eq([['false', 'dev']])
        expect(pkg_checksig_calls.size).to eq(1)
      end

      it 'packs the GPG keys and the built RPMs into the tarball' do
        contents = run_build

        expect(contents).to include('./SIMP/GPGKEYS/RPM-GPG-KEY-test')
        expect(contents).to include("./SIMP/noarch/#{File.basename(rpm_file)}")
      end
    end
  end
end
