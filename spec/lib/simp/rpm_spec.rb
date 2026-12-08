# frozen_string_literal: true

require 'fileutils'
require 'simp/rpm'
require 'spec_helper'
require 'tmpdir'

describe Simp::RPM do
  before :all do
    dir          = File.expand_path('files', File.dirname(__FILE__))
    @spec_file   = File.join(dir, 'testpackage.spec')
    @spec_obj    = described_class.new(@spec_file)

    @m_spec_file = File.join(dir, 'testpackage-multi.spec')
    @m_spec_obj  = described_class.new(@m_spec_file)

    @rpm_file    = File.join(dir, 'testpackage-1-0.noarch.rpm')
    @rpm_obj     = described_class.new(@rpm_file)

    @d_spec_file = File.join(dir, 'testpackage-dist.spec')
    @d_spec_obj  = described_class.new(@d_spec_file)

    @d_rpm_file    = File.join(dir, 'testpackage-1-0.el7.noarch.rpm')
    @d_rpm_obj     = described_class.new(@d_rpm_file)

    @rc0_spec_file = File.join(dir, 'testpackage-rc0.spec')
    @rc0_spec_obj  = described_class.new(@rc0_spec_file)

    # FIXME
    #    @signed_rpm_file = File.join( dir, 'testpackage-1-0.noarch.rpm' )
    #    @signed_rpm_obj  = Simp::RPM.new( @signed_rpm_file )
  end

  describe 'class #initialize' do
    it 'initializes w/unsigned RPM (smoke test)' do
      expect(@rpm_obj.class).to eq described_class
    end

    # FIXME
    #    it 'initializes w/signed RPM (smoke test)' do
    #      expect( @signed_rpm_obj.class ).to eq Simp::RPM
    #    end

    it 'initializes w/spec file (smoke test)' do
      expect(@spec_obj.class).to eq described_class
    end

    it 'initializes w/multi-package spec file (smoke test)' do
      expect(@m_spec_obj.class).to eq described_class
    end

    it 'fails to initialize when rpm source cannot be opened' do
      expect { described_class.new('/does/not/exist/') }.to raise_error(RuntimeError)
    end
  end

  describe 'getter methods' do
    describe '#packages' do
      it 'returns packages' do
        expect(@rpm_obj.packages).to eq ['testpackage']
        #        expect( @signed_rpm_obj.packages ).to eq ['testpackage']
        expect(@spec_obj.packages).to eq ['testpackage']
        expect(@m_spec_obj.packages).to eq ['testpackage', 'testpackage-doc']
      end
    end

    describe '#basename' do
      it 'returns basename' do
        expect(@rpm_obj.basename).to eq 'testpackage'
        #        expect( @signed_rpm_obj.basename ).to eq 'testpackage'
        expect(@spec_obj.basename).to eq 'testpackage'
        expect(@m_spec_obj.basename).to eq 'testpackage'
        expect(@m_spec_obj.basename('testpackage')).to eq 'testpackage'
        expect(@m_spec_obj.basename('testpackage-doc')).to eq 'testpackage-doc'
      end

      it 'fails when invalid package specified' do
        expect { @rpm_obj.basename('oops') }.to raise_error(ArgumentError)
        #        expect { @signed_rpm_obj.basename('oops') }.to raise_error(ArgumentError)
        expect { @spec_obj.basename('oops') }.to raise_error(ArgumentError)
        expect { @m_spec_obj.basename('oops') }.to raise_error(ArgumentError)
      end
    end

    describe '#version' do
      it 'returns version' do
        expect(@rpm_obj.version).to eq '1'
        #        expect( @signed_rpm_obj.version ).to eq '1'
        expect(@spec_obj.version).to eq '1'
        expect(@m_spec_obj.version).to eq '1'
        expect(@m_spec_obj.version('testpackage')).to eq '1'
        expect(@m_spec_obj.version('testpackage-doc')).to eq '1.0.1'
        expect(@rc0_spec_obj.version).to eq '1.0.0'
      end

      it 'fails when invalid package specified' do
        expect { @rpm_obj.version('oops') }.to raise_error(ArgumentError)
        #        expect { @signed_rpm_obj.version('oops') }.to raise_error(ArgumentError)
        expect { @spec_obj.version('oops') }.to raise_error(ArgumentError)
        expect { @m_spec_obj.version('oops') }.to raise_error(ArgumentError)
      end
    end

    describe '#release' do
      it 'returns release' do
        expect(@rpm_obj.release).to eq '0'
        #        expect( @signed_rpm_obj.release ).to eq '0'
        expect(@spec_obj.release).to eq '0'
        expect(@m_spec_obj.release).to eq '0'
        expect(@m_spec_obj.release('testpackage')).to eq '0'
        expect(@m_spec_obj.release('testpackage-doc')).to eq '2'
        expect(@rc0_spec_obj.release).to eq 'rc0'
      end

      it 'fails when invalid package specified' do
        expect { @rpm_obj.release('oops') }.to raise_error(ArgumentError)
        #        expect { @signed_rpm_obj.release('oops') }.to raise_error(ArgumentError)
        expect { @spec_obj.release('oops') }.to raise_error(ArgumentError)
        expect { @m_spec_obj.release('oops') }.to raise_error(ArgumentError)
      end
    end

    describe '#full_version' do
      it 'returns full_version' do
        expect(@rpm_obj.full_version).to eq '1-0'
        #        expect( @signed_rpm_obj.full_version ).to eq '1-0'
        expect(@spec_obj.full_version).to eq '1-0'
        expect(@m_spec_obj.full_version).to eq '1-0'
        expect(@m_spec_obj.full_version('testpackage')).to eq '1-0'
        expect(@m_spec_obj.full_version('testpackage-doc')).to eq '1.0.1-2'
      end

      it 'fails when invalid package specified' do
        expect { @rpm_obj.full_version('oops') }.to raise_error(ArgumentError)
        #        expect { @signed_rpm_obj.full_version('oops') }.to raise_error(ArgumentError)
        expect { @spec_obj.full_version('oops') }.to raise_error(ArgumentError)
        expect { @m_spec_obj.full_version('oops') }.to raise_error(ArgumentError)
      end
    end

    describe '#name' do
      it 'returns name' do
        expect(@rpm_obj.name).to eq 'testpackage-1-0'
        #        expect( @signed_rpm_obj.name ).to eq 'testpackage-1-0'
        expect(@spec_obj.name).to eq 'testpackage-1-0'
        expect(@m_spec_obj.name).to eq 'testpackage-1-0'
        expect(@m_spec_obj.name('testpackage')).to eq 'testpackage-1-0'
        expect(@m_spec_obj.name('testpackage-doc')).to eq 'testpackage-doc-1.0.1-2'
      end

      it 'fails when invalid package specified' do
        expect { @rpm_obj.name('oops') }.to raise_error(ArgumentError)
        #        expect { @signed_rpm_obj.name('oops') }.to raise_error(ArgumentError)
        expect { @spec_obj.name('oops') }.to raise_error(ArgumentError)
        expect { @m_spec_obj.name('oops') }.to raise_error(ArgumentError)
      end
    end

    describe '#arch' do
      it 'returns arch' do
        expect(@rpm_obj.arch).to eq 'noarch'
        #        expect( @signed_rpm_obj.arch ).to eq 'noarch'
        expect(@spec_obj.arch).to eq 'noarch'
        expect(@m_spec_obj.arch).to eq 'noarch'
        expect(@m_spec_obj.arch('testpackage')).to eq 'noarch'
        expect(@m_spec_obj.arch('testpackage-doc')).to eq 'noarch'
      end

      it 'fails when invalid package specified' do
        expect { @rpm_obj.arch('oops') }.to raise_error(ArgumentError)
        #        expect { @signed_rpm_obj.arch('oops') }.to raise_error(ArgumentError)
        expect { @spec_obj.arch('oops') }.to raise_error(ArgumentError)
        expect { @m_spec_obj.arch('oops') }.to raise_error(ArgumentError)
      end
    end

    describe '#signature' do
      it 'returns signature' do
        expect(@rpm_obj.signature).to be_nil
        #        expect( @signed_rpm_obj.signature ).to eq 'xxxx'
        expect(@spec_obj.signature).to be_nil
        expect(@m_spec_obj.signature).to be_nil
        expect(@m_spec_obj.signature('testpackage')).to be_nil
        expect(@m_spec_obj.signature('testpackage-doc')).to be_nil
      end

      it 'fails when invalid package specified' do
        expect { @rpm_obj.signature('oops') }.to raise_error(ArgumentError)
        #        expect { @signed_rpm_obj.signature('oops') }.to raise_error(ArgumentError)
        expect { @spec_obj.signature('oops') }.to raise_error(ArgumentError)
        expect { @m_spec_obj.signature('oops') }.to raise_error(ArgumentError)
      end
    end

    describe '#rpm_name' do
      it 'returns rpm_name' do
        expect(@rpm_obj.rpm_name).to eq 'testpackage-1-0.noarch.rpm'
        #        expect( @signed_rpm_obj.rpm_name ).to eq 'testpackage-1-0.noarch.rpm'
        expect(@spec_obj.rpm_name).to eq 'testpackage-1-0.noarch.rpm'
        expect(@m_spec_obj.rpm_name).to eq 'testpackage-1-0.noarch.rpm'
        expect(@m_spec_obj.rpm_name('testpackage')).to eq 'testpackage-1-0.noarch.rpm'
        expect(@m_spec_obj.rpm_name('testpackage-doc')).to eq 'testpackage-doc-1.0.1-2.noarch.rpm'
      end

      it 'fails when invalid package specified' do
        expect { @rpm_obj.rpm_name('oops') }.to raise_error(ArgumentError)
        #        expect { @signed_rpm_obj.rpm_name('oops') }.to raise_error(ArgumentError)
        expect { @spec_obj.rpm_name('oops') }.to raise_error(ArgumentError)
        expect { @m_spec_obj.rpm_name('oops') }.to raise_error(ArgumentError)
      end
    end

    describe '#has_dist_tag?' do
      it 'returns has_dist_tag?' do
        expect(@rpm_obj.has_dist_tag?).to be false
        #        expect( @signed_rpm_obj.has_dist_tag?).to eq false
        expect(@d_rpm_obj.has_dist_tag?).to be true
        expect(@spec_obj.has_dist_tag?).to be false
        expect(@d_spec_obj.has_dist_tag?).to be true
      end

      it 'fails when invalid package specified' do
        expect { @rpm_obj.has_dist_tag?('oops') }.to raise_error(ArgumentError)
        #        expect { @signed_rpm_obj.has_dist_tag?('oops') }.to raise_error(ArgumentError)
        expect { @d_rpm_obj.has_dist_tag?('oops') }.to raise_error(ArgumentError)
        expect { @spec_obj.has_dist_tag?('oops') }.to raise_error(ArgumentError)
        expect { @m_spec_obj.has_dist_tag?('oops') }.to raise_error(ArgumentError)
        expect { @d_spec_obj.has_dist_tag?('oops') }.to raise_error(ArgumentError)
      end
    end

    describe '#dist' do
      before :each do
        @pre_env = ENV.fetch('SIMP_RPM_dist', nil)
        ENV['SIMP_RPM_dist'] = nil
      end

      after :each do
        ENV['SIMP_RPM_dist'] = @pre_env
      end

      it 'returns dist' do
        allow(described_class).to receive(:system_dist).and_return('.testdist')
        rpm_obj    = described_class.new(@rpm_file)
        d_rpm_obj  = described_class.new(@d_rpm_file)
        spec_obj   = described_class.new(@spec_file)
        d_spec_obj = described_class.new(@d_spec_file)

        expect(rpm_obj.dist).to eq '.testdist'
        expect(d_rpm_obj.dist).to eq '.el7'
        expect(spec_obj.dist).to eq '.testdist'
        expect(d_spec_obj.dist).to eq '.testdist'
      end

      context 'when ENV[SIMP_RPM_dist] is set' do
        before :each do
          @_pre_env = ENV.fetch('SIMP_RPM_dist', nil)
          ENV['SIMP_RPM_dist'] = 'foo'
        end

        after :each do
          ENV['SIMP_RPM_dist'] = @_pre_env
        end

        it 'returns target dist for spec files when SIMP_RPM_dist is set' do
          rpm_obj    = described_class.new(@rpm_file)
          spec_obj   = described_class.new(@spec_file)
          d_spec_obj = described_class.new(@d_spec_file)
          described_class.new(@m_spec_file)
          d_rpm_obj = described_class.new(@d_rpm_file)

          expect(rpm_obj.has_dist_tag?).to be false
          expect(spec_obj.has_dist_tag?).to be false
          expect(d_rpm_obj.has_dist_tag?).to be true
          expect(d_spec_obj.has_dist_tag?).to be true

          expect(d_spec_obj.dist).to eq '.foo'
          expect(d_spec_obj.full_version).to match(%r{\.foo$})
          expect(d_spec_obj.name).to match(%r{\.foo$})
          expect(d_spec_obj.release).to match(%r{\.foo$})

          # The RPMs are already created as .el7; no env vars or hinting
          # should affect them
          expect(d_rpm_obj.dist).to eq '.el7'
        end
      end

      it 'fails when invalid package specified' do
        expect { @rpm_obj.dist('oops') }.to raise_error(ArgumentError)
        #        expect { @signed_rpm_obj.dist('oops') }.to raise_error(ArgumentError)
        expect { @d_rpm_obj.dist('oops') }.to raise_error(ArgumentError)
        expect { @spec_obj.dist('oops') }.to raise_error(ArgumentError)
        expect { @m_spec_obj.dist('oops') }.to raise_error(ArgumentError)
        expect { @d_spec_obj.dist('oops') }.to raise_error(ArgumentError)
      end
    end
  end

  #   describe '#newer? and #package_newer?' do
  #   end
  #
  #   describe '#valid_package?' do
  #   end
  #
  #   describe '.copy_wo_vcs?' do
  #   end
  #
  #   describe '.execute?' do
  #   end

  describe '.get_info' do
    it 'extracts correct information from a .spec file' do
      info = described_class.get_info(@spec_file)
      expect(info.fetch(:basename)).to eq 'testpackage'
      expect(info.fetch(:version)).to eq '1'
      expect(info.fetch(:release)).to eq '0'
      expect(info.fetch(:full_version)).to eq '1-0'
      expect(info.fetch(:name)).to eq 'testpackage-1-0'
      expect(info.fetch(:arch)).to eq 'noarch'
      expect(info[:signature]).to be_nil
      expect(info.fetch(:rpm_name)).to eq 'testpackage-1-0.noarch.rpm'
    end

    it 'extracts correct information from an .rpm file' do
      info = described_class.get_info(@rpm_file)
      expect(info.fetch(:basename)).to eq 'testpackage'
      expect(info.fetch(:version)).to eq '1'
      expect(info.fetch(:release)).to eq '0'
      expect(info.fetch(:full_version)).to eq '1-0'
      expect(info.fetch(:name)).to eq 'testpackage-1-0'
      expect(info.fetch(:arch)).to eq 'noarch'
      expect(info[:signature]).to be_nil
      expect(info.fetch(:rpm_name)).to eq 'testpackage-1-0.noarch.rpm'
    end

    it 'extracts correct information for all entries from a multi-package .spec file' do
      info = described_class.get_info(@m_spec_file)
      expect(info.size).to eq 2
      expect(info[0].fetch(:basename)).to eq 'testpackage'
      expect(info[0].fetch(:version)).to eq '1'
      expect(info[0].fetch(:release)).to eq '0'
      expect(info[0].fetch(:full_version)).to eq '1-0'
      expect(info[0].fetch(:name)).to eq 'testpackage-1-0'
      expect(info[0].fetch(:arch)).to eq 'noarch'
      expect(info[0][:signature]).to be_nil
      expect(info[0].fetch(:rpm_name)).to eq 'testpackage-1-0.noarch.rpm'

      expect(info[1].fetch(:basename)).to eq 'testpackage-doc'
      expect(info[1].fetch(:version)).to eq '1.0.1'
      expect(info[1].fetch(:release)).to eq '2'
      expect(info[1].fetch(:full_version)).to eq '1.0.1-2'
      expect(info[1].fetch(:name)).to eq 'testpackage-doc-1.0.1-2'
      expect(info[1].fetch(:arch)).to eq 'noarch'
      expect(info[1][:signature]).to be_nil
      expect(info[1].fetch(:rpm_name)).to eq 'testpackage-doc-1.0.1-2.noarch.rpm'
    end

    it 'fails to when rpm source cannot be opened' do
      expect { described_class.get_info('/does/not/exist/') }.to raise_error(RuntimeError)
    end
  end

  describe '.vercmp' do
    # Expected values are from `rpm --eval '%{lua: print(rpm.vercmp(a, b))}'`
    [
      ['7.0.0', '7.0.0', 0],
      ['7.0.1', '7.0.0', 1],
      ['1.10', '1.9', 1],
      ['1.0.0', '1.0', 1],
      ['007', '7', 0],
      ['7.0.0~alpha.1', '7.0.0', -1],
      ['7.0.0~rc1', '7.0.0', -1],
      ['7.0.0~1', '7.0.0', -1],
      ['7.0.0~20261208', '7.0.0', -1],
      ['7.0.0~rc.1', '7.0.0~beta.2', 1],
      ['7.0.0~alpha.1', '7.0.0~1', -1],
      ['7.0.0~alpha.1', '6.4.0', 1],
      ['1.0^git1', '1.0', 1],
      ['1.0^git1', '1.0.1', -1],
      ['1.el8_10', '1.el8_9', 1],
      ['1.el8_10', '1.el8', 1],
      ['1.el10', '1.el9', 1],
      ['1.0a', '1.0', 1],
      ['1.1', '1.rc1', 1],
      ['1_0', '1.0', 0],
    ].each do |one, two, expected|
      it "orders #{one} and #{two} as RPM does" do
        expect(described_class.vercmp(one, two)).to eq expected
        expect(described_class.vercmp(two, one)).to eq(-expected)
      end
    end
  end

  describe '.comparable_version' do
    def version(string)
      described_class.comparable_version(string)
    end

    it 'sorts a tilde pre-release before its release' do
      expect(version('7.0.0~alpha.1-1.el9')).to be < version('7.0.0-1.el9')
      expect(version('7.0.0~rc1-1.el9')).to be < version('7.0.0-1.el9')
      expect(version('7.0.0~20261208-1.el9')).to be < version('7.0.0-1.el9')
    end

    it 'sorts a tilde pre-release after an earlier release' do
      expect(version('7.0.0~alpha.1-1.el9')).to be > version('6.4.0')
    end

    it 'compares the release when the versions match' do
      expect(version('6.6.0-2.el8')).to be > version('6.6.0-1.el8')
      expect(version('6.6.1-1.el8')).to be > version('6.6.0-2.el8')
      expect(version('6.6.0-1.el8_10')).to be > version('6.6.0-1.el8_9')
    end

    it 'ignores the release when one side has none' do
      expect(version('6.4.0-1.el8')).to eq version('6.4.0')
    end

    it 'fails without a version' do
      expect { version('') }.to raise_error(ArgumentError)
    end
  end

  describe '#package_newer?' do
    it 'compares against a tilde pre-release' do
      expect(@rpm_obj.newer?('testpackage-1~rc1-0.noarch.rpm')).to be true
    end
  end

  describe '.load_rpm_build_metadata' do
    it 'loads what .create_rpm_build_metadata wrote' do
      Dir.mktmpdir do |project_dir|
        FileUtils.mkdir_p(File.join(project_dir, 'dist'))
        FileUtils.cp(@rpm_file, File.join(project_dir, 'dist'))

        described_class.create_rpm_build_metadata(project_dir)
        metadata = described_class.load_rpm_build_metadata(
          File.join(project_dir, 'dist', 'logs', 'last_rpm_build_metadata.yaml'),
        )

        rpm = metadata['rpms'][File.basename(@rpm_file)]
        expect(rpm['timestamp']).to be_a(Time)
        expect(rpm['metadata'][:arch]).to eq('noarch')
      end
    end
  end

  #   describe '.indent' do
  #   end
end
