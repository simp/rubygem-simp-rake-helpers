# frozen_string_literal: true

require 'fileutils'
require 'rake'
require 'simp/rake/build/auto'
require 'spec_helper'
require 'tmpdir'

describe Simp::Rake::Build::Auto do
  let(:fixtures_dir) { File.expand_path('../../files', File.dirname(__FILE__)) }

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

  describe '#existing_overlay_tarball' do
    let(:auto) { Dir.chdir(@base_dir) { described_class.new(@base_dir) } }
    let(:tar_file) { File.join(@base_dir, 'SIMP.tar.gz') }

    before :each do
      FileUtils.touch(tar_file)
      allow(auto).to receive(:sleep)
    end

    def reuse(reposync_only:, prompt:, build_overlay:)
      auto.existing_overlay_tarball(tar_file, reposync_only, prompt, build_overlay, false)
    end

    it 'builds a tarball when there is none' do
      FileUtils.rm(tar_file)

      expect(reuse(reposync_only: false, prompt: false, build_overlay: false)).to be(false)
    end

    context 'with SIMP_BUILD_reposync_only=yes' do
      it 'does not reuse the tarball when SIMP_BUILD_overlay=no' do
        expect { expect(reuse(reposync_only: true, prompt: false, build_overlay: false)).to be(false) }
          .to output(%r{will be overwritten}).to_stdout
      end

      it 'does not prompt or reuse the tarball' do
        expect($stdin).not_to receive(:gets)

        expect { expect(reuse(reposync_only: true, prompt: true, build_overlay: true)).to be(false) }
          .to output(%r{will be overwritten}).to_stdout
      end
    end

    context 'without SIMP_BUILD_reposync_only' do
      it 'reuses the tarball when SIMP_BUILD_overlay=no' do
        expect(reuse(reposync_only: false, prompt: false, build_overlay: false)).to eq(tar_file)
      end

      it 'builds a tarball when SIMP_BUILD_overlay=yes' do
        expect(reuse(reposync_only: false, prompt: false, build_overlay: true)).to be(false)
      end

      it 'reuses the tarball when the prompt is answered with the default' do
        allow($stdin).to receive(:gets).and_return("\n")

        expect { expect(reuse(reposync_only: false, prompt: true, build_overlay: true)).to eq(tar_file) }
          .to output.to_stdout
      end

      it 'builds a tarball when the prompt is answered y, after asking again on invalid input' do
        allow($stdin).to receive(:gets).and_return("maybe\n", "y\n")

        expect { expect(reuse(reposync_only: false, prompt: true, build_overlay: true)).to be(false) }
          .to output(%r{Invalid input: 'maybe'}).to_stdout
      end
    end
  end
end
