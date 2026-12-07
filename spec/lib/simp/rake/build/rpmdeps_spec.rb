# frozen_string_literal: true

require 'simp/rake/build/rpmdeps'
require 'spec_helper'
require 'tmpdir'
require 'yaml'

describe 'Simp::Rake::Build::RpmDeps#get_version_requires' do
  let(:pkg) { 'pupmod-foo-bar' }

  context 'with valid version specifications' do
    {
      '1.0.0' => ['Requires: pupmod-foo-bar = 1.0.0'],
      '> 2.0.0' => ['Requires: pupmod-foo-bar > 2.0.0'],
      '< 3.0.0' => ['Requires: pupmod-foo-bar < 3.0.0'],
      '>= 4.0.0 < 5.0.0' => ['Requires: pupmod-foo-bar >= 4.0.0',
                             'Requires: pupmod-foo-bar < 5.0.0'],
      '5.x' => ['Requires: pupmod-foo-bar >= 5.0.0',
                'Requires: pupmod-foo-bar < 6.0.0'],
      '6.4.x' => ['Requires: pupmod-foo-bar >= 6.4.0',
                  'Requires: pupmod-foo-bar < 7.0.0'],
      nil => ['Requires: pupmod-foo-bar']
    }.each do |input, output|
      it do
        expect(Simp::Rake::Build::RpmDeps.get_version_requires(pkg, input)).to eq output
      end
    end
  end

  context 'with SIMP_PKG_upper_bound_recommends=yes' do
    around(:each) do |example|
      original = ENV.fetch('SIMP_PKG_upper_bound_recommends', nil)
      ENV['SIMP_PKG_upper_bound_recommends'] = 'yes'
      example.run
    ensure
      ENV['SIMP_PKG_upper_bound_recommends'] = original
    end

    {
      '1.0.0' => ['Requires: pupmod-foo-bar = 1.0.0'],
      '> 2.0.0' => ['Requires: pupmod-foo-bar > 2.0.0'],
      '< 3.0.0' => ['Requires: pupmod-foo-bar',
                    'Recommends: pupmod-foo-bar < 3.0.0'],
      '>= 4.0.0 < 5.0.0' => ['Requires: pupmod-foo-bar >= 4.0.0',
                             'Recommends: pupmod-foo-bar < 5.0.0'],
      '5.x' => ['Requires: pupmod-foo-bar >= 5.0.0',
                'Recommends: pupmod-foo-bar < 6.0.0'],
      nil => ['Requires: pupmod-foo-bar']
    }.each do |input, output|
      it "writes the upper bound of #{input.inspect} as Recommends" do
        expect(Simp::Rake::Build::RpmDeps.get_version_requires(pkg, input)).to eq output
      end
    end
  end

  context 'with invalid version specifications' do
    it do
      expect {
        Simp::Rake::Build::RpmDeps.get_version_requires(pkg, '1.0.0.1')
      }.to raise_error(SIMPRpmDepVersionException)
    end

    it(nil, :pending => "FIXME regex doesn't catch this") do
      expect {
        Simp::Rake::Build::RpmDeps.get_version_requires(pkg, '<= 3.0.0')
      }.to raise_error(SIMPRpmDepVersionException)
    end
  end
end

# In the tests below, a 'managed' component is one with an entry in the
# simp-core/build/rpm/dependencies.yaml. It is a module, whose RPM
# dependencies, obsoletes, and/or release qualifier need to be managed.
#
# An 'unmanaged' component is a module that has no special packaging needs.
# It has no obsoletes, can use the default release qualifier of 0, and needs
# no adjustments to the dependencies it advertises in its metadata.json file.
#
describe 'Simp::Rake::Build::RpmDeps#generate_rpm_meta_files' do
  let(:files_dir) { File.join(File.dirname(__FILE__), 'files') }
  let(:rpm_metadata) do
    YAML.load_file(File.join(files_dir, 'dependencies.yaml'))
  end

  before :each do
    @tmp_dir = Dir.mktmpdir(File.basename(__FILE__))
    FileUtils.cp_r(files_dir, @tmp_dir)
  end

  after :each do
    FileUtils.remove_entry_secure @tmp_dir
  end

  context 'managed component with a name change (obsoletes)' do
    it 'generates requires file with obsoletes' do
      mod_dir = File.join(@tmp_dir, 'files', 'changed_name_mod')
      Simp::Rake::Build::RpmDeps.generate_rpm_meta_files(mod_dir, rpm_metadata)

      requires_file = File.join(mod_dir, 'build', 'rpm_metadata', 'requires')
      expect(File.exist?(requires_file)).to be true
      expected = <<EOM
Obsoletes: pupmod-oldowner-changed_name_mod < 2.5.0-2016.1.obsolete
Provides: pupmod-oldowner-changed_name_mod = 2.5.0-2016.1.obsolete
Requires: pupmod-foo1-bar1 = 1.0.0
Requires: pupmod-foo2-bar2 > 2.0.0
Requires: pupmod-foo3-bar3 < 3.0.0
Requires: pupmod-foo4-bar4 >= 4.0.0
Requires: pupmod-foo4-bar4 < 5.0.0
Requires: pupmod-foo5-bar5 >= 5.0.0
Requires: pupmod-foo5-bar5 < 6.0.0
Requires: pupmod-foo6-bar6 >= 6.4.0
Requires: pupmod-foo6-bar6 < 7.0.0
EOM
      actual = File.read(requires_file)
      expect(actual).to eq expected

      release_file = File.join(mod_dir, 'build', 'rpm_metadata', 'release')
      expect(File.exist?(release_file)).to be false
    end
  end

  context 'managed component with a subset of metadata.json deps, external deps and a release' do
    it 'generates both a requires file and a release file from dependencies.yaml' do
      mod_dir = File.join(@tmp_dir, 'files', 'managed_mod')
      Simp::Rake::Build::RpmDeps.generate_rpm_meta_files(mod_dir, rpm_metadata)

      requires_file = File.join(mod_dir, 'build', 'rpm_metadata', 'requires')
      expect(File.exist?(requires_file)).to be true

      # expected should not include pupmod-puppetlabs-apt
      expected = <<EOM
Requires: pupmod-puppetlabs-stdlib >= 3.2.0
Requires: pupmod-puppetlabs-stdlib < 5.0.0
Requires: pupmod-ceritsc-yum >= 0.9.6
Requires: pupmod-ceritsc-yum < 1.0.0
Requires: pupmod-richardc-datacat >= 1.2.3
Requires: pupmod-richardc-datacat <=3.4.5
Requires: rubygem-puppetserver-toml >= 0.1.2
Requires: rubygem-puppetserver-blackslate >= 2.1.2.4-1
Requires: rubygem-puppetserver-blackslate < 2.2.0.0
EOM
      actual = File.read(requires_file)
      expect(actual).to eq expected

      release_file = File.join(mod_dir, 'build', 'rpm_metadata', 'release')
      expect(File.exist?(release_file)).to be true
      expect(File.read(release_file)).to match(%r{^2017.0$})
    end
  end

  context 'managed component with only a release' do
    it 'generates a release file from dependencies.yaml' do
      mod_dir = File.join(@tmp_dir, 'files', 'release_only_mod')
      Simp::Rake::Build::RpmDeps.generate_rpm_meta_files(mod_dir, rpm_metadata)

      requires_file = File.join(mod_dir, 'build', 'rpm_metadata', 'requires')
      expect(File.exist?(requires_file)).to be true

      expected = <<EOM
Requires: pupmod-puppetlabs-stdlib >= 3.2.0
Requires: pupmod-puppetlabs-stdlib < 5.0.0
EOM
      actual = File.read(requires_file)
      expect(actual).to eq expected

      release_file = File.join(mod_dir, 'build', 'rpm_metadata', 'release')
      expect(File.exist?(release_file)).to be true
      expect(File.read(release_file)).to match(%r{^2017.2$})
    end
  end

  context 'unmanaged component' do
    it 'replaces requires file with metadata.json dependencies' do
      mod_dir = File.join(@tmp_dir, 'files', 'unmanaged_mod')
      Simp::Rake::Build::RpmDeps.generate_rpm_meta_files(mod_dir, rpm_metadata)

      # expected should overwritten with simply dependencies in order
      # they were listed in metadata.json
      expected = <<EOM
Requires: pupmod-puppetlabs-inifile >= 1.6.0
Requires: pupmod-puppetlabs-inifile < 2.0.0
Requires: pupmod-puppetlabs-postgresql >= 4.8.0
Requires: pupmod-puppetlabs-postgresql < 5.0.0
Requires: pupmod-puppetlabs-puppetdb >= 5.1.2
Requires: pupmod-puppetlabs-puppetdb < 6.0.0
Requires: pupmod-puppetlabs-stdlib >= 4.13.1
Requires: pupmod-puppetlabs-stdlib < 5.0.0
EOM
      requires_file = File.join(mod_dir, 'build', 'rpm_metadata', 'requires')
      expect(File.exist?(requires_file)).to be true

      actual = File.read(requires_file)
      expect(actual).to eq expected

      original = File.readlines(File.join(files_dir, 'unmanaged_mod',
                                          'build', 'rpm_metadata', 'requires'))
      expect(actual).not_to eq original

      release_file = File.join(mod_dir, 'build', 'rpm_metadata', 'release')
      expect(File.exist?(release_file)).to be false
    end
  end

  context 'ignores obsoletes when version obsoleted is newer than this version' do
    it 'generates requires file with no obsoletes' do
      mod_dir = File.join(@tmp_dir, 'files', 'obsoletes_too_new_mod')
      Simp::Rake::Build::RpmDeps.generate_rpm_meta_files(mod_dir, rpm_metadata)

      requires_file = File.join(mod_dir, 'build', 'rpm_metadata', 'requires')
      expect(File.exist?(requires_file)).to be true

      # expected should not include pupmod-puppetlabs-apt
      expected = <<EOM
Requires: pupmod-foo1-bar1 = 1.0.0
Requires: pupmod-foo2-bar2 > 2.0.0
EOM
      actual = File.read(requires_file)
      expect(actual).to eq expected
    end
  end

  context 'with SIMP_PKG_upper_bound_recommends=yes' do
    around(:each) do |example|
      original = ENV.fetch('SIMP_PKG_upper_bound_recommends', nil)
      ENV['SIMP_PKG_upper_bound_recommends'] = 'yes'
      example.run
    ensure
      ENV['SIMP_PKG_upper_bound_recommends'] = original
    end

    it 'writes metadata.json upper bounds as Recommends' do
      mod_dir = File.join(@tmp_dir, 'files', 'changed_name_mod')
      Simp::Rake::Build::RpmDeps.generate_rpm_meta_files(mod_dir, rpm_metadata)

      expected = <<EOM
Obsoletes: pupmod-oldowner-changed_name_mod < 2.5.0-2016.1.obsolete
Provides: pupmod-oldowner-changed_name_mod = 2.5.0-2016.1.obsolete
Requires: pupmod-foo1-bar1 = 1.0.0
Requires: pupmod-foo2-bar2 > 2.0.0
Requires: pupmod-foo3-bar3
Recommends: pupmod-foo3-bar3 < 3.0.0
Requires: pupmod-foo4-bar4 >= 4.0.0
Recommends: pupmod-foo4-bar4 < 5.0.0
Requires: pupmod-foo5-bar5 >= 5.0.0
Recommends: pupmod-foo5-bar5 < 6.0.0
Requires: pupmod-foo6-bar6 >= 6.4.0
Recommends: pupmod-foo6-bar6 < 7.0.0
EOM
      requires_file = File.join(mod_dir, 'build', 'rpm_metadata', 'requires')
      expect(File.read(requires_file)).to eq expected
    end

    it 'rewrites a requires file that still holds upper bounds as Requires' do
      mod_dir = File.join(@tmp_dir, 'files', 'unmanaged_mod')
      ENV['SIMP_PKG_upper_bound_recommends'] = 'no'
      Simp::Rake::Build::RpmDeps.generate_rpm_meta_files(mod_dir, rpm_metadata)
      requires_file = File.join(mod_dir, 'build', 'rpm_metadata', 'requires')
      expect(File.read(requires_file)).to match(%r{^Requires: pupmod-puppetlabs-stdlib < 5\.0\.0$})

      ENV['SIMP_PKG_upper_bound_recommends'] = 'yes'
      Simp::Rake::Build::RpmDeps.generate_rpm_meta_files(mod_dir, rpm_metadata)
      content = File.read(requires_file)
      expect(content).not_to match(%r{^Requires: \S+ <})
      expect(content).to match(%r{^Recommends: pupmod-puppetlabs-stdlib < 5\.0\.0$})
    end

    it 'writes dependencies.yaml and external upper bounds as Recommends' do
      mod_dir = File.join(@tmp_dir, 'files', 'managed_mod')
      Simp::Rake::Build::RpmDeps.generate_rpm_meta_files(mod_dir, rpm_metadata)

      expected = <<EOM
Requires: pupmod-puppetlabs-stdlib >= 3.2.0
Recommends: pupmod-puppetlabs-stdlib < 5.0.0
Requires: pupmod-ceritsc-yum >= 0.9.6
Recommends: pupmod-ceritsc-yum < 1.0.0
Requires: pupmod-richardc-datacat >= 1.2.3
Recommends: pupmod-richardc-datacat <=3.4.5
Requires: rubygem-puppetserver-toml >= 0.1.2
Requires: rubygem-puppetserver-blackslate >= 2.1.2.4-1
Recommends: rubygem-puppetserver-blackslate < 2.2.0.0
EOM
      requires_file = File.join(mod_dir, 'build', 'rpm_metadata', 'requires')
      expect(File.read(requires_file)).to eq expected
    end
  end

  context 'dependency from dependencies.yaml not found in metadata.json' do
    it 'fails when dep in depedencies.yaml is not found in metadata.json' do
      mod_dir = File.join(@tmp_dir, 'files', 'unknown_dep_mod')
      err_msg = "Could not find 'oops/unknown' dependency in #{mod_dir}/metadata.json"
      expect {
        Simp::Rake::Build::RpmDeps.generate_rpm_meta_files(mod_dir, rpm_metadata)
      }.to raise_error(err_msg)
    end
  end

  context 'malformed dependency version' do
    it 'fails for managed component with invalid dep version in metadata.json' do
      mod_dir = File.join(@tmp_dir, 'files', 'malformed_dep_meta_mod')
      err_msg = "Unable to parse 'foo1/bar1' dependency version '1.0.0.1' in #{mod_dir}/metadata.json"
      expect {
        Simp::Rake::Build::RpmDeps.generate_rpm_meta_files(mod_dir, rpm_metadata)
      }.to raise_error(err_msg)
    end

    it 'fails for unmanaged component with invalid dep version in metadata.json' do
      rpm_meta = rpm_metadata.dup
      rpm_meta['malformed_dep_meta_mod'] = nil
      mod_dir = File.join(@tmp_dir, 'files', 'malformed_dep_meta_mod')
      err_msg = "Unable to parse 'foo1/bar1' dependency version '1.0.0.1' in #{mod_dir}/metadata.json"
      expect {
        Simp::Rake::Build::RpmDeps.generate_rpm_meta_files(mod_dir, rpm_meta)
      }.to raise_error(err_msg)
    end
  end
end
