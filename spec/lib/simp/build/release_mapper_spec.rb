# frozen_string_literal: true

require 'spec_helper'
require 'simp/build/release_mapper'

describe Simp::Build::ReleaseMapper do
  let(:files_dir) { File.expand_path('../files/release_mapper', File.dirname(__FILE__)) }
  let(:mappings_path) { File.join(files_dir, 'release_mappings.yaml') }
  let(:empty_iso_dir) { File.join(files_dir, 'fake_isos_empty') }

  let(:iso_paths) do
    pwd = File.join(files_dir, 'fake_isos')

    {
      'c7-64' => File.join(pwd, 'CentOS-7-x86_64-DVD-1511.iso'),
      'r7-64' => File.join(pwd, 'RedHat-7.2-x86_64-DVD.iso'),
      'c7-64-1503-1' => File.join(pwd, 'CentOS-7-x86_64-DVD-1503-01.iso'),
      'c67-64-1' => File.join(pwd, 'CentOS-6.7-x86_64-bin-DVD1.iso'),
      'c67-64-2' => File.join(pwd, 'CentOS-6.7-x86_64-bin-DVD2.iso'),
      'bad' => File.join(pwd, 'this', 'path', 'should', 'fail'),
      'c67-false-positive' => File.join(pwd, 'CentOS-6.7-false-positive.iso')
    }
  end

  let(:mapper) { described_class.new('5.1.X', mappings_path) }

  describe '#initialize' do
    it 'runs without errors' do
      expect { described_class.new('5.1.X', mappings_path) }.not_to raise_error
    end

    it 'raises an error for an unrecognized release' do
      expect { described_class.new('0.0.X', mappings_path) }.to raise_error(Simp::Build::SIMPBuildException, %r{is not a recognized SIMP release})
    end
  end

  describe '#sanitize_iso_list' do
    it 'returns a 1-element list given a valid file' do
      list = mapper.sanitize_iso_list(iso_paths['c7-64'])

      expect(list).to be_a(Array)
      expect(list.size).to eq 1
    end

    it 'returns a 2-element list given two valid files (delimited by ":")' do
      list = mapper.sanitize_iso_list([iso_paths['c67-64-1'], iso_paths['c67-64-2']].join(':'))

      expect(list).to be_a(Array)
      expect(list.size).to eq 2
    end

    it 'returns a list with one iso given the file' do
      list = mapper.sanitize_iso_list(iso_paths['c7-64'])

      expect(list).to be_a(Array)
      expect(list).to all(include('.iso'))
    end

    it 'returns a list of isos in a directory' do
      list = mapper.sanitize_iso_list(File.dirname(iso_paths['c7-64']))

      expect(list).to be_a(Array)
      expect(list).to all(include('.iso'))
    end

    it 'returns an empty list for a non-existent path' do
      list = mapper.sanitize_iso_list(iso_paths['bad'])

      expect(list).to be_a(Array)
      expect(list).to be_empty
    end

    it 'returns an empty list for an empty directory' do
      list = mapper.sanitize_iso_list(empty_iso_dir)

      expect(list).to be_a(Array)
      expect(list).to be_empty
    end
  end

  describe '#get_flavor' do
    it 'detects CentOS flavor for known file' do
      list = [iso_paths['c7-64']]
      data = mapper.get_flavor(list)

      expect(data['flavor']).to eq('CentOS')
      expect(data['isos']).to eq(list)
    end

    it 'detects RedHat flavor for known file' do
      list = [iso_paths['r7-64']]
      data = mapper.get_flavor(list)

      expect(data['flavor']).to eq('RedHat')
      expect(data['isos']).to eq(list)
    end

    it 'detects RedHat flavor and correct ISO from multiple files' do
      list = [iso_paths['c67-64-1'], iso_paths['c67-64-2'], iso_paths['r7-64']]
      data = mapper.get_flavor(list)

      expect(data['flavor']).to eq('RedHat')
      expect(data['isos']).to eq([iso_paths['r7-64']])
    end

    it 'detects CentOS flavor and correct ISOs from multiple files' do
      mapper = described_class.new('4.2.X', mappings_path)
      list   = [iso_paths['c67-64-1'], iso_paths['c67-64-2'], iso_paths['r7-64']]
      data   = mapper.get_flavor(list)

      expect(data['flavor']).to eq('CentOS')
      expect(data['isos']).to eq([iso_paths['c67-64-1'], iso_paths['c67-64-2']])
    end

    it 'returns nil when unable to detect a known flavor' do
      # Not every host has a command to read ISOs with
      allow(Simp::Rake::Build::Media).to receive(:iso_treeinfo).and_return(nil)
      list = [iso_paths['c67-64-1'], iso_paths['c67-64-2']]

      expect(mapper.get_flavor(list)).to be_nil
    end

    it 'detects CentOS flavor when checksums are enabled' do
      mapper = described_class.new('4.2.X', mappings_path, true)
      list   = [iso_paths['c67-64-1'], iso_paths['c67-64-2'], iso_paths['c67-false-positive']]

      expect(mapper.get_flavor(list)['flavor']).to eq('CentOS')
    end

    # The sizes match, so the flavor is a size-level candidate, but the
    # checksums do not account for every ISO the flavor expects.  This used to
    # fall through and report the flavor with an empty ISO list, which
    # `build:auto` then silently skipped unpacking.
    it 'returns nil when checksums are enabled and verification fails' do
      mapper = described_class.new('4.2.X', mappings_path, true)
      list   = [iso_paths['c67-false-positive']]

      expect(mapper.get_flavor(list)).to be_nil
    end

    it 'does not report a flavor with an empty ISO list' do
      mapper = described_class.new('4.2.X', mappings_path, true)
      list   = [iso_paths['c67-false-positive']]
      data   = mapper.get_flavor(list)

      expect(data && data['isos']).not_to eq([])
    end
  end

  describe '#get_flavor_from_treeinfo' do
    let(:media) { Simp::Rake::Build::Media }
    let(:unlisted) { iso_paths['c67-64-1'] }
    let(:oracle7) do
      { 'family' => 'Oracle Linux Server', 'version' => '7.9', 'arch' => 'x86_64', 'repositories' => [] }
    end
    let(:mapper) { described_class.new('5.1.X', mappings_path, os_version: '7', arch: 'x86_64') }

    before(:each) do
      allow(media).to receive_messages(iso_treeinfo: nil, iso_install_media?: true)
    end

    it 'accepts an unlisted ISO of a RHEL-compatible family, major version and arch' do
      allow(media).to receive(:iso_treeinfo).with(unlisted).and_return(oracle7)
      data = mapper.get_flavor([unlisted, iso_paths['c67-64-2']])

      expect(data['flavor']).to eq('RedHat')
      expect(data['isos']).to eq([unlisted])
      expect(data['os_version']).to eq('7.9')
      expect(data['mock_cfg']).to eq('epel-7-x86_64.cfg')
    end

    it 'reports the OS version as major.minor' do
      allow(media).to receive(:iso_treeinfo).with(unlisted).and_return(oracle7.merge('version' => '7.9.0'))
      expect(mapper.get_flavor([unlisted])['os_version']).to eq('7.9')

      allow(media).to receive(:iso_treeinfo).with(unlisted).and_return(oracle7.merge('version' => '7'))
      expect(mapper.get_flavor([unlisted])['os_version']).to eq('7.0')
    end

    it 'prefers an ISO listed in the mappings file' do
      expect(media).not_to receive(:iso_treeinfo)
      data = mapper.get_flavor([unlisted, iso_paths['r7-64']])

      expect(data['isos']).to eq([iso_paths['r7-64']])
    end

    {
      'another major version' => { 'version' => '8.10' },
      'another architecture' => { 'arch' => 'aarch64' },
      'a family that is not RHEL-compatible' => { 'family' => 'Fedora' },
      'the CentOS Stream family' => { 'family' => 'CentOS Stream', 'version' => '7' },
      'no version' => { 'version' => nil }
    }.each do |what, values|
      it "rejects an ISO with #{what}" do
        allow(media).to receive(:iso_treeinfo).with(unlisted).and_return(oracle7.merge(values))

        expect(mapper.get_flavor([unlisted])).to be_nil
      end
    end

    it 'rejects an ISO without a .treeinfo' do
      expect(mapper.get_flavor([unlisted])).to be_nil
    end

    it 'accepts any architecture when none was given' do
      mapper = described_class.new('5.1.X', mappings_path, os_version: '7')
      allow(media).to receive(:iso_treeinfo).with(unlisted).and_return(oracle7.merge('arch' => 'aarch64'))

      expect(mapper.get_flavor([unlisted])['flavor']).to eq('RedHat')
    end

    it 'rejects every ISO when the major version to build is not known' do
      mapper = described_class.new('5.1.X', mappings_path)
      allow(media).to receive(:iso_treeinfo).with(unlisted).and_return(oracle7)

      expect(mapper.get_flavor([unlisted])).to be_nil
    end

    it 'rejects an ISO that lacks the repositories its .treeinfo names, or that SIMP built' do
      allow(media).to receive(:iso_treeinfo).with(unlisted).and_return(oracle7)
      allow(media).to receive(:iso_install_media?).with(unlisted, []).and_return(false)

      expect(mapper.get_flavor([unlisted])).to be_nil
    end

    it 'picks the install media over other ISOs with a matching .treeinfo' do
      boot_iso = iso_paths['c67-64-2']
      allow(media).to receive(:iso_treeinfo).and_return(oracle7)
      allow(media).to receive(:iso_install_media?).with(boot_iso, []).and_return(false)

      expect(mapper.get_flavor([boot_iso, unlisted])['isos']).to eq([unlisted])
    end

    it 'does not match a flavor that needs more than one ISO' do
      mapper = described_class.new('4.9.X', mappings_path, os_version: '6')
      allow(media).to receive(:iso_treeinfo).with(unlisted).and_return(oracle7.merge('version' => '6.9'))

      expect(mapper.get_flavor([unlisted])).to be_nil
    end

    context 'when checksums are enabled' do
      let(:mapper) { described_class.new('5.1.X', mappings_path, true, os_version: '7', arch: 'x86_64') }

      it 'rejects an unlisted ISO without reading its .treeinfo' do
        expect(media).not_to receive(:iso_treeinfo)

        expect(mapper.get_flavor([unlisted])).to be_nil
      end

      it 'rejects a listed ISO that fails its checksum, whatever its .treeinfo says' do
        allow(media).to receive(:iso_treeinfo).and_return(oracle7)
        bad_checksum = iso_paths['r7-64']
        allow(mapper).to receive(:`).with(%(sha256sum "#{bad_checksum}")).and_return("0000  #{bad_checksum}\n")

        expect(mapper.get_flavor([bad_checksum])).to be_nil
      end

      it 'says why unlisted ISOs are not accepted' do
        expect { mapper.autoscan_unpack_list(unlisted) }
          .to raise_error(Simp::Build::SIMPBuildException, %r{Checksums are enabled, so only the listed ISOs are accepted})
      end
    end

    it 'fails when more than one ISO matches' do
      allow(media).to receive(:iso_treeinfo).with(unlisted).and_return(oracle7)
      allow(media).to receive(:iso_treeinfo).with(iso_paths['c67-64-2']).and_return(oracle7.merge('family' => 'AlmaLinux'))

      expect { mapper.get_flavor([unlisted, iso_paths['c67-64-2']]) }
        .to raise_error(Simp::Build::SIMPBuildException, %r{More than one ISO is install media.*DVD1\.iso.*DVD2\.iso}m)
    end
  end

  describe '#autoscan_unpack_list' do
    it 'autodetects 5.1.X unpack ISO from multiple directories' do
      path_string = [File.dirname(iso_paths['c7-64']), empty_iso_dir].join(':')
      data        = mapper.autoscan_unpack_list(path_string)

      expect(data).not_to be_nil
      expect(data['flavor']).to eq('CentOS')
      expect(data['isos']).to eq [iso_paths['c7-64']]
    end

    it 'autodetects 4.2.X unpack ISOs from multiple directories' do
      path_string = [File.dirname(iso_paths['c67-64-1']), empty_iso_dir].join(':')
      mapper      = described_class.new('4.2.X', mappings_path, true)
      data        = mapper.autoscan_unpack_list(path_string)

      expect(data).not_to be_nil
      expect(data['flavor']).to eq('CentOS')
      expect(data['isos'].sort).to eq [iso_paths['c67-64-1'], iso_paths['c67-64-2']]
    end

    it 'raises an error when no disks are found' do
      expect { mapper.autoscan_unpack_list(iso_paths['bad']) }.to raise_error(Simp::Build::SIMPBuildException, %r{No suitable ISOs found})
    end

    it "raises an error when no disks match the target's flavors" do
      allow(Simp::Rake::Build::Media).to receive(:iso_treeinfo).and_return(nil)
      path_string = [iso_paths['c67-64-1'], iso_paths['c67-64-2']].join(':')

      expect { mapper.autoscan_unpack_list(path_string) }.to raise_error(Simp::Build::SIMPBuildException, %r{No flavors for target release})
    end

    it 'raises an error when checksums are enabled and verification fails' do
      mapper = described_class.new('4.2.X', mappings_path, true)

      expect { mapper.autoscan_unpack_list(iso_paths['c67-false-positive']) }.to raise_error(Simp::Build::SIMPBuildException, %r{No flavors for target release})
    end
  end
end
