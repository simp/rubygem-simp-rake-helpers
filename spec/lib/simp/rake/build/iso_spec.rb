# frozen_string_literal: true

require 'fileutils'
require 'rake'
require 'simp/rake/build/iso'
require 'simp/rpm'
require 'spec_helper'
require 'tmpdir'

describe Simp::Rake::Build::Iso do
  around :each do |example|
    saved_application = Rake.application
    saved_umask = File.umask
    Rake.application = Rake::Application.new

    Dir.mktmpdir do |dir|
      @dir = dir
      example.run
    end
  ensure
    Rake.application = saved_application
    File.umask(saved_umask)
  end

  let!(:iso) do
    allow_any_instance_of(described_class).to receive(:init_member_vars) # rubocop:disable RSpec/AnyInstance
    described_class.new(@dir).tap do |iso|
      iso.instance_variable_set(:@run_dir, @dir)
      iso.instance_variable_set(:@base_dir, @dir)
      iso.instance_variable_set(:@build_dir, File.join(@dir, 'build'))
      iso.instance_variable_set(:@distro_build_dir, File.join(@dir, 'build'))
      iso.instance_variable_set(:@dvd_dir, File.join(@dir, 'DVD_Overlay'))
    end
  end

  before :each do
    FileUtils.mkdir_p(File.join(@dir, 'DVD_Overlay'))
    FileUtils.touch(File.join(@dir, 'DVD_Overlay', 'SIMP-DVD-RedHat-7.0.0-1.tar.gz'))
  end

  describe 'iso:build' do
    it 'reads the base OS from the name of each tarball in a directory' do
      expect { Rake::Task['iso:build'].invoke(File.join(@dir, 'DVD_Overlay'), @dir) }
        .to raise_error(%r{No unpacked DVD directories found for 'RedHat'})
    end
  end

  describe 'iso:src' do
    path = ENV.fetch('PATH', '').split(File::PATH_SEPARATOR)
    installed = ->(cmd) { path.any? { |dir| File.executable?(File.join(dir, cmd)) } }

    before(:each) { Rake::Task.define_task('tar:build') }

    def host(command)
      allow(Facter::Core::Execution).to receive(:which) { |cmd| "/usr/bin/#{cmd}" if cmd == command }
    end

    it 'makes the ISO with xorrisofs, without options that the EL8 one lacks' do
      host('xorrisofs')
      expect(iso).to receive(:sh).with(%r{\Axorrisofs (?!.*-[ug]id ).* -o SIMP-7\.0\.0-1\.src\.iso \. -- -chown_r 0 / -- -chgrp_r 0 / --\z})

      Rake::Task['iso:src'].invoke
    end

    it 'makes the ISO with mkisofs when the host has no xorrisofs' do
      host('mkisofs')
      expect(iso).to receive(:sh).with(%r{\Amkisofs -uid 0 -gid 0 .* -o SIMP-7\.0\.0-1\.src\.iso \.\z})

      Rake::Task['iso:src'].invoke
    end

    ['xorrisofs', 'mkisofs'].each do |command|
      it "makes root own the files and keeps their modes with #{command}", if: [command, 'xorriso'].all?(&installed) do
        host(command)
        private_file = File.join(@dir, 'private')
        FileUtils.touch(private_file)
        File.chmod(0o600, private_file)
        FileUtils.mkdir_p(File.join(@dir, 'build', 'build_keys'))
        FileUtils.touch(File.join(@dir, 'build', 'build_keys', 'key'))
        allow(iso).to receive(:sh) { |cmd| system(cmd, exception: true, err: File::NULL) }

        Rake::Task['iso:src'].invoke

        src_iso = File.join(@dir, 'SIMP-7.0.0-1.src.iso')
        listing = `xorriso -no_rc -indev stdio:#{src_iso} -find / -exec lsdl 2>/dev/null`
        expect(listing).to match(%r{^-rw-------\s+1\s+0\s+0\s.*'/private'$})
        expect(listing).not_to include('build_keys')
      end
    end
  end
end
