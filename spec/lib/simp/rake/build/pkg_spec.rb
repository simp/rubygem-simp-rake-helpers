# frozen_string_literal: true

require 'fileutils'
require 'simp/rake/build/pkg'
require 'simp/rpm'
require 'spec_helper'
require 'tmpdir'

describe Simp::Rake::Build::Pkg do
  let(:fixtures_dir) { File.expand_path('../../files', File.dirname(__FILE__)) }
  let(:rpm_file) { File.join(fixtures_dir, 'testpackage-1-0.noarch.rpm') }

  around :each do |example|
    Dir.mktmpdir do |base_dir|
      @base_dir = base_dir
      FileUtils.cp_r(File.join(fixtures_dir, 'simp_build', 'src'), base_dir)
      @dist_dir = File.join(base_dir, 'src', 'testpackage', 'dist')
      FileUtils.mkdir_p(@dist_dir)
      example.run
    end
  end

  describe '#populate_rpm_dir' do
    let(:rpm_dir) { File.join(@base_dir, 'RPMS') }
    let(:metadata_file) { File.join(@dist_dir, 'logs', 'last_rpm_build_metadata.yaml') }

    it 'copies the RPMs listed in the metadata that the build wrote' do
      FileUtils.cp(rpm_file, @dist_dir)
      Simp::RPM.create_rpm_build_metadata(File.dirname(@dist_dir))

      described_class.new(@base_dir).populate_rpm_dir(rpm_dir)

      expect(File).to exist(File.join(rpm_dir, 'noarch', File.basename(rpm_file)))
    end

    it 'names the metadata file when it is empty' do
      FileUtils.mkdir_p(File.dirname(metadata_file))
      FileUtils.touch(metadata_file)

      expect { described_class.new(@base_dir).populate_rpm_dir(rpm_dir) }
        .to raise_error(RuntimeError, %r{No RPMs listed in #{Regexp.escape(metadata_file)}})
    end
  end
end
