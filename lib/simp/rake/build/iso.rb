# frozen_string_literal: true

require 'simp/rake'
require 'simp/rake/build/constants'
require 'simp/rake/build/media'

module Simp; end
module Simp::Rake; end

class Simp::Rake::Build::Iso < Rake::TaskLib
  include Simp::Rake
  include Simp::Rake::Build::Constants

  def initialize(base_dir)
    init_member_vars(base_dir)

    define_tasks
  end

  def verbose
    ENV.fetch('SIMP_ISO_verbose', 'no') == 'yes'
  end

  def define_tasks
    File.umask(0o007)

    namespace :iso do
      task :prep do
        if $simp6
          @build_dir = $simp6_build_dir || @distro_build_dir
        end
      end

      # Remove packages from the given directory. The goal of this method is to help
      # get the distro to be as small as possible.
      # [:from_dir] Root directory to remove packages from (removes recursively)
      # [:exclude_dirs] Array of directories to not remove any packages from
      # [:exclude_pkgs] Array of packages to not remove
      def prune_packages(from_dir, exclude_dirs, exclude_pkgs, mkrepo = 'createrepo -p', use_hack = true)
        warn 'Starting to prune...'
        Dir.chdir(from_dir) do
          prune_count = 0

          Find.find('.') do |path|
            Find.prune if exclude_dirs.include?(File.basename(path))

            next unless %r{.*\.rpm}.match?(File.basename(path))

            # Get the package name from the RPM.
            # Note: an alternative method may be to just simply check the names
            # of the RPMs themselves instead of the names of the packages.
            pkg = nil
            if use_hack
              # The proper way (defined below) is way too slow, so this hack helps
              # speed up the process by reading the file directly. If the code is
              # not working, attempt this without using the hack, just be ready
              # to wait a long time for the code to complete.
              pkgname = File.basename(path).split('-').first
              File.open(path, 'r').each_line do |line|
                if encode_line(line) =~ %r{C\000(\S+\000)?(#{Regexp.escape(pkgname)}\S*)\000}
                  pkg = ::Regexp.last_match(2).split(%r{\000}).first
                  break
                end
              end
            else
              # Proper way to obtain the RPM's package name, but WAY too slow
              pkg = `rpm -qp --qf "%{NAME}" #{path} 2>/dev/null`.chomp
            end

            unless exclude_pkgs.include?(pkg)
              rm(path, :verbose => verbose)
              prune_count += 1
            end
          end
          warn "Info: Pruned #{prune_count} packages from #{from_dir}"

          if prune_count.positive?
            # Recreate the now-pruned repos
            basepath = '.'
            # This covers old versions of RHEL that don't follow the new
            # way of doing things.
            if (File.basename(from_dir) =~ %r{^RHEL}) && !Dir.glob('Server/*.rpm').empty?
              basepath = 'Server'
            end

            Dir.chdir(basepath) do
              cp(Dir.glob('repodata/*comps*.xml').first, 'simp_comps.xml')
              sh %(#{mkrepo} -g simp_comps.xml .)
              rm('simp_comps.xml')
            end
          end
        end
      end

      #         desc <<-EOM
      #       Build the SIMP ISO(s).
      #        * :tarball - Path of the source tarball or directory containing the source
      #            tarballs.
      #        * :unpacked_dvds - Path of the directory containing the unpacked base OS
      #            directories. Default is the current directory.
      #        * :prune - Flag for whether unwanted packages should be pruned prior to
      #            building the ISO. Default is true.
      #
      #        ENV vars:
      #          - Set `SIMP_ISO_verbose=yes` to report file operations as they happen.
      #            EOM
      task :build, [:tarball, :unpacked_dvds, :prune] => [:prep] do |_t, args|
        args.with_defaults(:unpacked_dvds => @run_dir.to_s, :prune => 'true')

        raise('Error: You must specify a source tarball or tarball directory!') if args.tarball.nil?

        tarball = File.expand_path(args.tarball)

        unless File.exist?(tarball)
          raise("Error: Could not find tarball at '#{tarball}'!")
        end

        reposync_location = File.join(@build_dir, 'yum_data', 'reposync')
        reposync_active = !Dir.glob(File.join(reposync_location, '**', 'repomd.xml')).empty?

        tarfiles = if File.directory?(tarball)
                     Dir.glob("#{tarball}/*.tar.gz")
                   else
                     [tarball]
                   end
        vermap = YAML.load_file(File.join(File.dirname(__FILE__), 'vermap.yaml'))

        tarfiles.each do |tball|
          namepieces = File.basename(tball, '.tar.gz').split('-')

          # SIMP 6
          if %r{^\d}.match?(namepieces[1])
            simpver = namepieces[1..2].join('-')
            baseos  = namepieces[3]
          else
            simpver = namepieces[3..].join('-')
            baseos  = namepieces[2]
          end

          iso_dirs = Dir.glob("#{File.expand_path(args.unpacked_dvds)}/#{baseos}*")
          if iso_dirs.empty?
            raise("Error: No unpacked DVD directories found for '#{baseos}' under '#{File.expand_path(args.unpacked_dvds)}'")
          end

          # Process each unpacked base OS ISO directory found
          iso_dirs.each do |dir|
            file = "#{dir}/.treeinfo"
            raise("ERROR: no file '#{file}'") unless File.file?(file)

            treeinfo  = Simp::Rake::Build::Media.read_treeinfo(file)
            dvd_repos = Simp::Rake::Build::Media.treeinfo_repositories(file)
            arch      = treeinfo['arch'] || '???'
            baseosver = Simp::Rake::Build::Media.media_version(dir, treeinfo['version']) || '???'
            mediaos   = Simp::Rake::Build::Media.media_name(treeinfo['family']) || baseos

            # Skip if SIMP version doesn't match target base OS version
            unless Array(vermap[simpver.split('.').first]).include?(baseosver.split('.').first)
              warn("Skipping #{dir}: could not find SIMP version mapping for #{simpver} for Base OS #{baseosver}")
              warn('Do you need to update vermap.yaml in the Gem?')

              next
            end

            # Stop before the slow steps if this host can't make the ISO
            Simp::Rake::Build::Media.iso_command(dir, Simp::Rake::Build::Media.usb_boot_tarball?(tball))

            mkrepo = (baseosver.split('.').first == '5') ? 'createrepo -s sha -p' : 'createrepo -p'

            @simp_dvd_dirs.each do |clean_dir|
              if File.directory?("#{dir}/#{clean_dir}")
                rm_rf("#{dir}/#{clean_dir}", :verbose => verbose)
              elsif File.file?("#{dir}/#{clean_dir}")
                raise("Error: #{dir}/#{clean_dir} is a file, expecting directory!")
              end
            end

            repo_target_dir = dir

            # If we've pulled in reposync directories, we expect them to
            # completely overwrite the directory of the same name in the
            # target ISO so no pruning is required
            #
            # Note: CASE MATTERS on the directory names
            if reposync_active
              # We're working with the new EL8+ layout, so we need to target
              # the SimpRepos subdirectory
              repo_target_dir = File.join(dir, 'SimpRepos')

              Simp::Rake::Build::Media.copy_reposync_repos(reposync_location, dir, dvd_repos, verbose: verbose)
            else
              # Prune unwanted packages
              begin
                system("tar --no-same-permissions -C #{repo_target_dir} -xzf #{tball} *simp_pkglist.txt")
              rescue StandardError
                # Does not matter if the command fails
              end

              pkglist_file = ENV.fetch(
                'SIMP_PKGLIST_FILE',
                File.join(dir, "#{baseosver.split('.').first}-simp_pkglist.txt"),
              )

              puts
              puts '-' * 80
              puts "### Pruning packages not in file '#{pkglist_file}'"
              puts
              puts '   (override this with `SIMP_PKGLIST_FILE=<file>`)'
              puts
              puts '-' * 80
              puts

              if (args.prune.casecmp('false') != 0) && File.exist?(pkglist_file)
                exclude_pkgs = []
                File.read(pkglist_file).each_line do |line|
                  next if %r{^(\s+|#.*)$}.match?(line)

                  exclude_pkgs.push(line.chomp)
                end
                prune_packages(dir, ['SIMP', 'SimpRepos'], exclude_pkgs, mkrepo)
              end
            end

            missing_repos = Simp::Rake::Build::Media.missing_repos(dir, dvd_repos)
            unless missing_repos.empty?
              raise(Simp::Rake::Build::Media.missing_repos_error(dir, missing_repos, reposync_active ? reposync_location : nil))
            end

            reposync_only = (ENV.fetch('SIMP_BUILD_reposync_only', 'no') == 'yes')
            if reposync_only && !reposync_active
              raise('ERROR: Reposync-only requested, but no reposync content found')
            end

            if reposync_only
              puts
              puts '-' * 80
              puts '### Reposync-Only Mode ###'
              puts
              puts '  Locally built packages will not be added'
              puts
              puts '-' * 80
              puts

              # Only add the ISO modifications
              unless system(%(tar --no-same-permissions --exclude="*.rpm" -C #{dir} -xzf #{tball}))
                raise("Error: Could not unpack '#{tball}' into '#{dir}'")
              end
            else
              # Add the SIMP code and ISO modifications
              unless system("tar --no-same-permissions -C #{dir} -xzf #{tball}")
                raise("Error: Could not unpack '#{tball}' into '#{dir}'")
              end

              # Pop the SIMP directory from the tarball into the correct spot
              # FIXME: This is a hack
              unless dir == repo_target_dir
                simpdir = File.join(dir, 'SIMP')

                if File.directory?(simpdir)
                  cp_r(simpdir, repo_target_dir, :verbose => verbose)
                  rm_rf(simpdir, :verbose => verbose)
                end
              end

              Dir.chdir("#{repo_target_dir}/SIMP") do
                # Add the SIMP Dependencies
                simp_base_ver = simpver.split('-').first

                if $simp6
                  yum_dep_location = File.join(@build_dir, 'yum_data', 'packages')
                else
                  simp_dep_src = %(SIMP#{simp_base_ver}_#{baseos}#{baseosver}_#{arch})
                  yum_dep_location = File.join(@build_dir, 'yum_data', simp_dep_src, 'packages')
                end

                yum_dep_rpms = Dir.glob(File.join(yum_dep_location, '*.rpm'))

                if !File.directory?(yum_dep_location) && !reposync_active
                  raise("Could not find dependency directory at #{yum_dep_location}")
                end

                if yum_dep_rpms.empty? && !reposync_active
                  raise("Could not find any dependency RPMs at #{yum_dep_location}")
                end

                # Add any one-off RPMs that you might want to add to your own build
                # These are *not* checked to make sure that they actually match your
                # environment
                aux_packages = File.join(File.dirname(yum_dep_location), 'aux_packages')
                if File.directory?(aux_packages)
                  yum_dep_rpms += Dir.glob(File.join(aux_packages, '*.rpm'))
                end

                yum_dep_rpms.each do |rpm|
                  rpm_arch = rpm.split('.')[-2]

                  unless File.directory?(rpm_arch)
                    mkdir(rpm_arch)
                  end

                  # Just in case this is a symlink, broken, or some other nonsense.
                  target_file = File.join(rpm_arch, File.basename(rpm))
                  rm_f(target_file) if File.exist?(target_file)

                  cp(rpm, rpm_arch, :verbose => verbose)
                end

                if !File.exist?('repodata/repomd.xml') && !system(%(#{mkrepo} .))
                  raise("Error: Could not run createrepo in #{Dir.pwd}")
                end
              end

              if reposync_active
                raise("Error: Could not run createrepo in #{Dir.pwd}") unless system(%(#{mkrepo} .))
              else
                ln_sf('noarch', arch, :verbose => verbose) if !File.directory?(arch) && File.directory?('noarch')
                raise("Could not find architecture '#{arch}' in the SIMP distribution") unless File.directory?(arch) || File.symlink?(arch)

                # Get everything set up properly...
                Dir.chdir(arch) do
                  Dir.glob('../*') do |rpm_dir|
                    # Don't dive into ourselves
                    next if File.basename(rpm_dir) == arch

                    Dir.glob(%(#{rpm_dir}/*.rpm)) do |source_rpm|
                      link_target = File.basename(source_rpm)
                      if File.exist?(source_rpm) && File.exist?(link_target) && (Pathname.new(source_rpm).realpath == Pathname.new(link_target).realpath)
                        next
                      end

                      ln_sf(source_rpm, link_target, :verbose => verbose)
                    end
                  end

                  raise("Error: Could not run createrepo in #{Dir.pwd}") unless system(%(#{mkrepo} .))
                end
              end
            end

            ### Munge the Repos

            # Create an Updates directory that is properly populated
            updates_readme = <<~README
                This directory houses updates to NON-MODULAR RPMs.

                DO NOT put modular RPMs in this directory or you will break your
                system updates!
            README

            updates_dir = File.join(dir, 'Updates')
            mkdir_p(updates_dir)

            Dir.chdir(updates_dir) do
              File.open('README', 'w') { |fh| fh.puts(updates_readme) }

              repos = Dir.glob(File.join('..', '**', 'repodata'))
              modular_repos = Dir.glob(File.join('..', '**', 'repodata', '*-modules.*'))
              non_modular_repos = repos.select { |x| modular_repos.grep(%r{^#{Regexp.escape(x)}}).empty? }
              non_modular_repos.map! { |x| File.split(x).first }
              non_modular_repos.delete_if { |x| x.match(%r{/SimpRepos|/SIMP}) }
              non_modular_repos.each do |non_modular_repo|
                Dir.glob(File.join(non_modular_repo, '**', '*.rpm')).each do |rpm|
                  # when non_modular_repo is '..', can still find RPMs we need
                  # to exclude
                  next if %r{/SimpRepos|/SIMP}.match?(rpm)

                  rpm_dest = File.basename(rpm)
                  if File.exist?(rpm) && File.exist?(rpm_dest) && (File.realpath(rpm) == File.realpath(rpm_dest))
                    next
                  end

                  ln_sf(rpm, rpm_dest, :verbose => verbose)
                end
              end

              raise("Error: Could not run createrepo in #{Dir.pwd}") unless system(%(#{mkrepo} .))
            end

            # New ISO Layout
            if reposync_active
              Dir.chdir(repo_target_dir) do
                gpgkeysdir = File.join('SIMP', 'GPGKEYS')

                if File.directory?(gpgkeysdir)
                  cp_r(gpgkeysdir, '.', :verbose => verbose)
                  rm_rf(gpgkeysdir, :verbose => verbose)
                end
              end
            end

            # NOTE: repoclosure doesn't work with modular repos, and probably
            # never can:
            #
            #    https://bugzilla.redhat.com/show_bug.cgi?id=1547041
            #
            # If an ISO somehow has *NO* modular repos/packages, than running
            # with SIMP_BUILD_repoclosure=yes is safe.  Otherwise, it will
            # probably fail even if all the packages depsolve cleanly in real
            # life
            if ENV.fetch('SIMP_BUILD_repoclosure', 'no') == 'yes'
              # Make sure we have all of the necessary RPMs!
              Rake::Task['pkg:repoclosure'].invoke(File.expand_path(dir))
            end

            # Do some sane chmod'ing and build ISO
            system("chmod -fR u+rwX,g+rX,o=g #{dir}")
            simp_output_name = "SIMP-#{simpver}-#{mediaos}-#{baseosver}-#{arch}"
            @simp_output_iso = "#{simp_output_name}.iso"

            # Boot menus that find the media by label can also boot from USB
            label = Simp::Rake::Build::Media.iso_label(simpver)
            usb_boot = !Simp::Rake::Build::Media.fill_menu_labels(dir, label).empty?

            mkisofs = Simp::Rake::Build::Media.iso_command(dir, usb_boot)
            Simp::Rake::Build::Media.copy_menu_to_efiboot(dir) if usb_boot
            Simp::Rake::Build::Media.link_duplicate_boot_files(dir)

            mkisofs_cmd = [mkisofs] + Simp::Rake::Build::Media.mkisofs_args(
              dir, label, @simp_output_iso,
              isohybrid_mbr: (Simp::Rake::Build::Media::ISOHYBRID_MBR if usb_boot),
              grub2_mbr: (Simp::Rake::Build::Media::GRUB2_HYBRID_MBR if usb_boot)
            )

            $stdout.puts "Running: #{mkisofs_cmd.join(' ')}"

            raise("Error: #{mkisofs} could not make '#{@simp_output_iso}'") unless system(*mkisofs_cmd)

            # Embed the validation checksum
            unless system("implantisomd5 --supported-iso #{@simp_output_iso}")
              raise("Error: implantisomd5 could not add the checksum to '#{@simp_output_iso}'")
            end
          end
        end

        # If we got here and didn't generate any ISOs, something went horribly wrong
        raise('Error: No ISO was built!') unless @simp_output_iso && File.exist?(@simp_output_iso)
      end

      #         desc <<-EOM
      #         Build the source ISO.
      #           Note: The process clobbers the temporary and built files, rebuilds the
      #           tarball(s) and packages the source ISO. Therefore it will take a
      #           while.
      #             * :key - The GPG key to sign the RPMs with. Defaults to 'prod'.
      #         EOM
      task :src, [:prep, :key] do |_t, args|
        args.with_defaults(:key => 'prod')

        if Dir.glob("#{@dvd_dir}/*.gz").empty?
          raise('Error: Could not find compiled source tarballs')
        end

        Rake::Task['tar:build']

        Dir.chdir(@base_dir) do
          File.basename(Dir.glob("#{@dvd_dir}/*.tar.gz").first, '.tar.gz') =~ %r{SIMP-DVD-[^-]+-(.+)}
          name = "SIMP-#{::Regexp.last_match(1)}"
          mkisofs = Simp::Rake::Build::Media.mkisofs_command
          # Make root own every file, and keep the modes. EL8's `xorrisofs` has no
          # `-uid` or `-gid`, but takes xorriso's own commands after a `--`.
          owner_args, owner_commands = if mkisofs == 'xorrisofs'
                                         ['-R', ' -- -chown_r 0 / -- -chgrp_r 0 / --']
                                       else
                                         ['-uid 0 -gid 0', '']
                                       end
          sh %(#{mkisofs} #{owner_args} -D -A #{name} -J -joliet-long -m ".git*" -m "./build/tmp" -m "./build/SRPMS" -m "./build/RPMS" -m "./build/build_keys" -o #{name}.src.iso .#{owner_commands})
        end
      end
    end
  end
end
