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

  around :each do |example|
    saved_application = Rake.application
    Rake.application = Rake::Application.new

    Dir.mktmpdir do |base_dir|
      @base_dir = base_dir
      FileUtils.cp_r(File.join(fixtures_dir, 'simp_build', 'src'), base_dir)
      example.run
    end
  ensure
    Rake.application = saved_application
  end

  describe 'tar:build' do
    let(:tar) { described_class.new(@base_dir) }
    let(:build_dir) { tar.instance_variable_get(:@build_dir) }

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

    it 'packs the GPG keys and the built RPMs into the tarball' do
      Dir.chdir(@base_dir) do
        Rake::Task['tar:build'].execute(Rake::TaskArguments.new([:key, :docs], [nil, 'false']))
      end

      contents = `tar -tzf #{$tarball_tgt}`.lines.map(&:chomp)

      expect(contents).to include('./SIMP/GPGKEYS/RPM-GPG-KEY-test')
      expect(contents).to include("./SIMP/noarch/#{File.basename(rpm_file)}")
    end
  end
end
