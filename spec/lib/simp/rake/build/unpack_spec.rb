# frozen_string_literal: true

require 'fileutils'
require 'rake'
require 'simp/rake/build/unpack'
require 'spec_helper'
require 'tmpdir'

describe Simp::Rake::Build::Unpack do
  let(:treeinfo) { File.expand_path('files/treeinfo/alma9', __dir__) }
  let(:out_dir) { File.join(@dir, 'out', 'RedHat9.4-x86_64') }

  path = ENV.fetch('PATH', '').split(File::PATH_SEPARATOR)
  installed = ->(cmd) { path.any? { |dir| File.executable?(File.join(dir, cmd)) } }

  around :each do |example|
    saved_application = Rake.application
    Rake.application = Rake::Application.new

    Dir.mktmpdir do |dir|
      @dir = dir
      example.run
    end
  ensure
    Rake.application = saved_application
  end

  before :each do
    allow_any_instance_of(described_class).to receive(:init_member_vars) # rubocop:disable RSpec/AnyInstance
    allow(ProgressBar).to receive(:create).and_return(Struct.new(:progress).new(0))
    described_class.new(@dir)
  end

  # Makes an ISO image and returns its path
  def make_iso
    tree = File.join(@dir, 'tree')
    FileUtils.mkdir_p([File.join(tree, 'BaseOS', 'repodata'), File.join(tree, 'empty')])
    FileUtils.cp(treeinfo, File.join(tree, '.treeinfo'))
    File.write(File.join(tree, 'BaseOS', 'repodata', 'repomd.xml'), 'repomd')
    File.write(File.join(tree, 'BaseOS', "it's a $x [1]*.rpm"), 'rpm')
    File.write(File.join(tree, 'EULA'), 'eula')
    File.symlink('EULA', File.join(tree, 'relative_link'))
    File.symlink('/etc/passwd', File.join(tree, 'absolute_link'))

    iso = File.join(@dir, "it's a dvd.iso")
    system('xorrisofs', '-quiet', '-r', '-o', iso, tree, exception: true, err: File::NULL)
    iso
  end

  def unpack(iso, reader: nil, exclude_repos: false)
    expect { Rake::Task['unpack'].invoke(iso, true, File.join(@dir, 'out'), reader, '9.4', exclude_repos) }
      .to output.to_stdout
  end

  ['xorriso', 'isoinfo'].each do |reader|
    context "with #{reader}", if: ['xorrisofs', 'file', reader].all?(&installed) do
      it 'unpacks every file, writable by its owner' do
        unpack(make_iso, reader: reader)

        expect(File.read(File.join(out_dir, 'EULA'))).to eq 'eula'
        expect(File.read(File.join(out_dir, 'BaseOS', "it's a $x [1]*.rpm"))).to eq 'rpm'
        expect(File.read(File.join(out_dir, 'BaseOS', 'repodata', 'repomd.xml'))).to eq 'repomd'
        expect(File.read(File.join(out_dir, '.treeinfo'))).to eq File.read(treeinfo)
        expect(File.stat(File.join(out_dir, 'EULA')).mode & 0o777).to eq(0o666 & ~File.umask)
      end

      it 'writes nothing in place of empty directories and symlinks' do
        unpack(make_iso, reader: reader)

        expect(Dir.children(out_dir)).to contain_exactly('.treeinfo', 'BaseOS', 'EULA')
      end

      it 'leaves out repositories and packages with exclude_repos' do
        unpack(make_iso, reader: reader, exclude_repos: true)

        expect(File).to exist(File.join(out_dir, 'EULA'))
        expect(Dir.glob(File.join(out_dir, 'BaseOS', '**', '*'))).to be_empty
      end

      it 'keeps files that are already there' do
        FileUtils.mkdir_p(out_dir)
        File.write(File.join(out_dir, 'EULA'), 'mine')
        unpack(make_iso, reader: reader)

        expect(File.read(File.join(out_dir, 'EULA'))).to eq 'mine'
      end
    end
  end

  it 'fails when the host has nothing to read the ISO with', if: ['xorrisofs', 'file'].all?(&installed) do
    iso = make_iso
    allow(Facter::Core::Execution).to receive(:which).and_return(nil)

    expect { Rake::Task['unpack'].invoke(iso, true, File.join(@dir, 'out')) }
      .to raise_error(%r{Could not find xorriso or isoinfo})
  end
end
