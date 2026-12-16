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
    ['xorrisofs', 'mkisofs'].each do |command|
      it "makes the ISO with #{command} when that is what the host has" do
        allow(Facter::Core::Execution).to receive(:which) { |cmd| "/usr/bin/#{cmd}" if cmd == command }
        Rake::Task.define_task('tar:build')
        expect(iso).to receive(:sh).with(%r{\A#{command} -r .* -o SIMP-7\.0\.0-1\.src\.iso \.\z})

        Rake::Task['iso:src'].invoke
      end
    end
  end
end
