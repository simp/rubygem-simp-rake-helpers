#!/usr/bin/rake -T
# frozen_string_literal: true

require 'open3'
require 'tempfile'
require 'simp/rake/build/constants'

module Simp; end
module Simp::Rake; end

class Simp::Rake::Build::Tar < Rake::TaskLib
  include Simp::Rake::Build::Constants

  def initialize(base_dir)
    init_member_vars(base_dir)

    define_tasks
  end

  # define rake tasks
  def define_tasks
    namespace :tar do
      task :prep do
        if $simp6
          @build_dir = $simp6_build_dir || @distro_build_dir
          @dvd_src = File.join(@build_dir, File.basename(@dvd_src))
        end

        if $tarball_tgt
          @dvd_dir = File.dirname($tarball_tgt)
        end
      end

      # With SIMP_BUILD_reposync_only=yes the ISO's SIMP packages come from
      # the reposync directory, so none are built here.
      def reposync_only?
        ENV.fetch('SIMP_BUILD_reposync_only', 'no') == 'yes'
      end

      # The RPMs named `<name>-<version>` among the packages the ISO gets
      def find_rpms(name)
        if reposync_only?
          # A mirror can hold source RPMs, which are not installable packages
          Dir.glob(File.join(@build_dir, 'yum_data', 'reposync', '**', "#{name}-[0-9]*.rpm"))
             .reject { |f| f.end_with?('.src.rpm') }
        else
          Dir.glob(File.join(@build_dir, 'SIMP', 'RPMS', '*', "#{name}-[0-9]*.rpm"))
        end
      end

      # The newest RPM named `<name>-<version>` in the reposync directory, by
      # RPM version.  It can hold several versions of a package, and neither
      # file times nor file names put them in version order.
      def newest_rpm(name)
        find_rpms(name).max_by { |f| Simp::RPM.comparable_version(Simp::RPM.new(f).full_version) }
      end

      # Stops the build when the DVD directory has no kickstarts, since the
      # tarball would make an ISO that cannot install.  `pkg:build` checks
      # the DVD directory in a build from source.
      def check_dvd_src
        dir = File.join(@dvd_src, 'ks')
        raise("Environment not suitable: Unable to find directory '#{dir}'") unless File.directory?(dir)
      end

      # Unpacks the files of `rpm` that match the cpio `pattern` into `dir`.
      # Not through a shell, so that a failure of either command is seen.
      def unpack_rpm(rpm, pattern, dir)
        errors = Tempfile.new('unpack-errors')
        statuses = Open3.pipeline(
          ['rpm2cpio', rpm],
          ['cpio', '-u', '--quiet', '-id', pattern],
          chdir: dir, err: errors,
        )
        raise("Error: Could not unpack #{rpm}:\n#{File.read(errors.path)}") unless statuses.all?(&:success?)
      ensure
        errors&.close!
      end

      # Unpacks the GPG keys shipped by the newest simp-gpgkeys RPM in the
      # reposync directory into `dest`, so that the keys on the ISO are the
      # ones in the package on the ISO.
      def copy_reposync_gpgkeys(dest)
        gpgkeys_rpm = newest_rpm('simp-gpgkeys')
        raise('Error: Could not find the simp-gpgkeys RPM in the reposync directory') unless gpgkeys_rpm

        Dir.mktmpdir do |dir|
          unpack_rpm(gpgkeys_rpm, './usr/share/simp/GPGKEYS/RPM-GPG-KEY*', dir)

          keys = Dir.glob(File.join(dir, 'usr', 'share', 'simp', 'GPGKEYS', 'RPM-GPG-KEY*'))
          raise("Error: Could not find any GPG keys in #{gpgkeys_rpm}") if keys.empty?

          # `dest` can hold hard links to the keys in the build directory.
          # Remove a key of the same name first, so that the copy does not
          # write through the link into that file.
          keys.each do |key|
            rm_f(File.join(dest, File.basename(key)))
            cp(key, dest)
          end
        end
      end

      def get_simp_version
        simp_rpm = reposync_only? ? newest_rpm('simp') : find_rpms('simp').max_by { |f| File.mtime(f) }
        raise("Could not find simp main RPM in #{reposync_only? ? 'the reposync' : 'output'} directory!") unless simp_rpm

        simp_version = Simp::RPM.new(simp_rpm).full_version

        # For picking up the correct RPM template
        ENV['SIMP_BUILD_version'] ||= simp_version

        simp_version
      end

      ##############################################################################
      # Main tasks
      ##############################################################################

      task :validate => [:prep] do |_t, _args|
        required_rpms = {
          'noarch' => [
            'rubygem-simp-cli',
            'simp',
            'simp-gpgkeys',
            'simp-utils',
            'simp-vendored-r10k',
          ]
        }

        simp_version = get_simp_version

        if Simp::RPM.comparable_version(simp_version) < Simp::RPM.comparable_version('6.4.0')
          required_rpms['noarch'] << 'simp-rsync'
        else
          required_rpms['noarch'] << 'simp-rsync-skeleton'
          required_rpms['noarch'] << 'simp-environment-skeleton'
          required_rpms['noarch'] << 'simp-selinux-policy'
        end

        if reposync_only?
          failures = required_rpms.values.flatten.select { |pkg| find_rpms(pkg).empty? }

          unless failures.empty?
            msg = ['Error: Could not find the following packages in the reposync directory:'] +
                  failures.map { |pkg| "  * #{pkg}" }

            raise(msg.join("\n"))
          end

          next
        end

        rpm_dir = File.join(@build_dir, 'SIMP', 'RPMS')
        raise("Could not find directory '#{rpm_dir}'") unless File.directory?(rpm_dir)

        Dir.chdir(rpm_dir) do
          failures = []
          required_rpms.each_key do |dir|
            raise("Could not find directory '#{File.join(rpm_dir, dir)}'") unless File.directory?(dir)

            Dir.chdir(dir) do
              required_rpms[dir].each do |pkg|
                if Dir.glob("#{pkg}-[0-9]*.rpm").empty?
                  failures << "  * #{pkg}"
                end
              end
            end
          end

          unless failures.empty?
            msg = ['Error: Could not find the following packages:'] +
                  failures +
                  ['Did "dist/logs/last_rpm_build_metadata.yaml" get generated in the build directory?']

            raise(msg.join("\n"))
          end
        end
      end

      #         desc <<-EOM
      #           Build the DVD tarball(s).
      #
      #             * :key - What key to use for signing the RPMs
      #             * :docs - Whether or not to build the documentation
      #         EOM
      #
      #           With SIMP_BUILD_reposync_only=yes, no RPMs are built or
      #           signed and the tarball holds only the ISO's other files.
      task :build, [:key, :docs] => [:prep] do |t, args|
        args.with_defaults(:docs => 'true')

        if reposync_only?
          check_dvd_src
        else
          Rake::Task['pkg:build'].invoke(args.docs, args.key)
          Rake::Task['pkg:checksig'].invoke
        end
        Rake::Task['tar:validate'].invoke

        target_dists = if $tarball_tgt
                         ['simp6']
                       else
                         @target_dists
                       end

        Parallel.map(
          target_dists,
          :in_processes => get_cpu_limit,
          :process => t.name,
        ) do |dist|
          base_dir = if $tarball_tgt
                       "#{@dvd_dir}/staging"
                     else
                       "#{@dvd_dir}/#{dist}/staging"
                     end

          destdir = "#{base_dir}/SIMP"

          # Build the staging area
          remove_entry_secure(destdir) if File.exist?(destdir)

          mkdir_p(destdir)

          Simp::RPM.copy_wo_vcs(@dvd_src, '.', base_dir)

          # An earlier build from source may have left its development key
          rm_f(Dir.glob("#{base_dir}/RPM-GPG-KEY-SIMP-Dev")) if reposync_only?

          # Copy in the GPG Public Keys from @build_dir
          mkdir_p("#{destdir}/GPGKEYS")
          ln(Dir.glob("#{@build_dir}/GPGKEYS/RPM-GPG-KEY*"), "#{destdir}/GPGKEYS", force: true)

          # Copy in the GPG Public Keys packaged by simp-gpgkeys
          simp_gpgkeys = File.join(@src_dir, 'assets', 'gpgkeys', 'GPGKEYS')
          if reposync_only?
            copy_reposync_gpgkeys("#{destdir}/GPGKEYS")
          elsif Dir.exist?(simp_gpgkeys)
            ln(Dir.glob("#{simp_gpgkeys}/RPM-GPG-KEY*"), "#{destdir}/GPGKEYS", force: true)
          end

          # Copy in the auto-build RPMs
          unless reposync_only?
            Dir.chdir("#{@build_dir}/SIMP/RPMS") do
              Dir.glob('*').each do |type|
                dest_type = type
                next unless File.directory?(type)

                if %r{i.*86}.match?(type)
                  dest_type = 'i386'
                end

                mkdir_p("#{destdir}/#{dest_type}")

                Dir.chdir(type) do
                  ln(Dir.glob("*.#{type}.rpm"), "#{destdir}/#{dest_type}", force: true)
                end
              end
            end
          end

          next unless args.docs.casecmp('true').zero?

          # Finally, the PDF docs if they exist.
          # In reposync-only mode they come from the simp-doc RPM on the ISO,
          # not from a checkout left by an earlier build from source.
          pdfs = reposync_only? ? [] : Dir.glob("#{@src_dir}/doc/pdf/*")
          if pdfs.empty?
            # If we don't have PDFs in the directory, yank them out of the
            # RPM itself!
            simp_doc_rpm = reposync_only? ? newest_rpm('simp-doc') : find_rpms('simp-doc').last
            unless simp_doc_rpm
              raise(StandardError, "Error: Could not find simp-doc*.rpm in the #{reposync_only? ? 'reposync directory' : 'build'}, something went very wrong")
            end

            Dir.mktmpdir do |dir|
              unpack_rpm(simp_doc_rpm, './usr/share/doc/simp-*/pdf/SIMP*.pdf', dir)

              Dir.chdir(dir) do
                pdf_docs = Dir.glob('usr/share/doc/simp-*/pdf/*.pdf')

                if pdf_docs.empty?
                  raise(StandardError, 'Error: Could not find any PDFs in the simp-doc RPM, aborting.')
                end

                pdf_docs.each do |pdf|
                  cp(pdf, base_dir)
                end
              end
            end
          else
            pdfs.each do |pdf|
              cp(pdf, base_dir)
            end
          end
        end

        # FIXME: this is a horribad way of sharing with `build:auto`
        $simp_tarballs = {}

        target_dists = if $tarball_tgt
                         ['simp6']
                       else
                         @target_dists
                       end

        target_dists.each do |dist|
          if $tarball_tgt
            dvd_tarball = File.basename($tarball_tgt)
            base_dir = "#{@dvd_dir}/staging"
          else
            base_dir = "#{@dvd_dir}/#{dist}/staging"
            dvd_name = ['SIMP', 'DVD', dist, get_simp_version]
            dvd_tarball = "#{dvd_name.join('-')}.tar.gz"
          end

          mkdir_p(base_dir)

          Dir.chdir(base_dir) do
            sh %(tar --owner 0 --group 0 --exclude-vcs --mode=u=rwX,g=rX,o=rX -cpzf "../#{dvd_tarball}" ./*)
            unless $tarball_tgt
              mv("../#{dvd_tarball}", @dvd_dir)
            end
          end

          puts "Package DVD: #{@dvd_dir}/#{dvd_tarball}"
          $simp_tarballs[dist] = "#{@dvd_dir}/#{dvd_tarball}"
          rm_rf(base_dir)
        end
      end
    end
  end
end
