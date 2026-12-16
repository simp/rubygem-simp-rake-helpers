# frozen_string_literal: true

require 'ruby-progressbar'
require 'shellwords'
require 'simp/rake'
require 'simp/rake/build/constants'
require 'simp/rake/build/media'

module Simp; end
module Simp::Rake; end

class Simp::Rake::Build::Unpack < Rake::TaskLib
  include Simp::Rake
  include Simp::Rake::Build::Constants

  def initialize(base_dir)
    init_member_vars(base_dir)

    define_tasks
  end

  def define_tasks
    # !/usr/bin/rake -T

    #       desc "Unpack an ISO. Unpacks a RHEL-compatible ISO into
    #       <targetdir>/RedHat<version>-<arch>, identifying it from its
    #       .treeinfo (or, without one, from a rhel-server-* or CentOS-* name).
    #        * :iso_path - Full path to the ISO image to unpack.
    #        * :merge - If true, then automatically merge any existing
    #          directories. Defaults to prompting.
    #        * :targetdir - The parent directory for the to-be-created directory
    #          containing the unpacked ISO. Defaults to the current directory.
    #        * :isoinfo - The isoinfo (or xorriso) executable to read the ISO with.
    #          Defaults to 'xorriso', or 'isoinfo' when there is no xorriso.
    #        * :version - optional override for the <version> number (e.g., '7.0' instead of '7')
    #        * :exclude_repos - Don't unpack repos or packages when true
    #
    #       "
    task :unpack, [:iso_path, :merge, :targetdir, :isoinfo, :version, :exclude_repos] do |_t, args|
      args.with_defaults(
        :iso_path => '',
        :targetdir => Dir.pwd,
        :merge => false,
        :version => false,
        :exclude_repos => false,
      )

      iso_path      = args.iso_path
      targetdir     = args.targetdir
      merge         = args.merge
      version       = args.version
      exclude_repos = args.exclude_repos

      # Checking for valid arguments
      File.exist?(args.iso_path) or
        raise 'Error: You must provide the full path and filename of the ISO image.'

      `file --keep-going #{Shellwords.escape(iso_path)}`.split(':')[1..].to_s.include?('ISO') or
        raise 'Error: The file provided is not a valid ISO.'

      iso_reader = if args.isoinfo.to_s.empty?
                     Simp::Rake::Build::Media.iso_reader
                   else
                     which(args.isoinfo, true)
                   end

      # Identify the media from its .treeinfo
      treeinfo = Simp::Rake::Build::Media.iso_treeinfo(iso_path, iso_reader)
      baseos = Simp::Rake::Build::Media.baseos(treeinfo && treeinfo['family'])

      pieces = File.basename(iso_path, '.iso').split('-')

      # Mappings of ISO name to target directory name.
      # This is a hash of hashes to provide room for growth.
      dvd_map = {
        # RHEL structure as provided from RHN:
        #   rhel-server-<version>-<arch>-<whatever>
        'rhel' => {
          'baseos' => 'RedHat',
          'version' => version || pieces[2],
          'arch' => pieces[3]
        },
        # CentOS structure as provided from the CentOS website:
        #   CentOS-<version>-<arch>-<whatever>
        'CentOS' => {
          'baseos' => 'CentOS',
          'version' => version || pieces[1],
          'arch' => pieces[2]
        }
      }

      # Determine the target directory
      map = if baseos
              { 'baseos' => baseos, 'version' => version || treeinfo['version'], 'arch' => treeinfo['arch'] }
            else
              dvd_map[pieces[0]]
            end
      map.nil? and raise "Error: Could not find a mapping for '#{iso_path}'."
      out_dir = "#{File.expand_path(targetdir)}/#{map['baseos']}#{map['version']}-#{map['arch']}"

      # Attempt a merge
      if File.exist?(out_dir) && (merge.to_s.strip == 'false')
        puts "Directory '#{out_dir}' already exists! Would you like to merge? [Yn]?"
        unless $stdin.gets.strip.match?(%r{^(y.*|$)}i)
          puts "Skipping #{iso_path}"
          next
        end
      end

      puts "Target dir: #{out_dir}"
      mkdir_p(out_dir)

      # Unpack the ISO
      iso_files = Simp::Rake::Build::Media.iso_files(iso_path, iso_reader)
      raise "Error: Could not list the files in '#{iso_path}' with #{iso_reader}." if iso_files.empty?

      progress = ProgressBar.create(:title => 'Unpacking', :total => iso_files.size)

      # Starting the reader once for each file is slow
      iso_files.each_slice(100) do |iso_entries|
        targets = iso_entries.to_h { |iso_entry| [iso_entry, "#{out_dir}#{iso_entry}"] }
        targets.reject! { |_iso_entry, target| File.exist?(target) || File.symlink?(target) }
        targets.reject! do |_iso_entry, target|
          next unless exclude_repos && target =~ %r{\.rpm$|repodata|repomd.xml}

          puts "  [exclude_repos] SKIPPING repo/package file: #{target}"
          true
        end

        targets.each_value { |target| FileUtils.mkdir_p(File.dirname(target)) }
        unless targets.empty? || Simp::Rake::Build::Media.extract_iso_files(iso_path, targets, iso_reader)
          raise "Error: Could not extract files from '#{iso_path}' into '#{out_dir}' with #{iso_reader}."
        end

        progress.progress += iso_entries.size
      end

      # The repodata directory needs to exist (but not be copied) for el7 distros
      FileUtils.mkdir_p("#{out_dir}/repodata") if map['version'].to_s.start_with?('7')
    end
  end
end
