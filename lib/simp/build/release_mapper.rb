# frozen_string_literal: true

require 'yaml'
require 'simp/rake/build/media'

module Simp; end

module Simp::Build
  class SIMPBuildException < StandardError; end

  # Maps a target SIMP release to the base OS ISOs required to build it.
  #
  # Reads a `release_mappings.yaml` (from simp-core's
  # `build/distributions/<distro>/<version>/<arch>/`) and matches a set of
  # candidate ISO files against the flavors known for the target release.
  #
  # An ISO that isn't listed is still accepted when its `.treeinfo` file says
  # it is install media for one of those flavors, so that any RHEL-compatible
  # DVD of the right major version and architecture can be built from. Such
  # an ISO has no checksum to verify it by, so it is only accepted when
  # checksums are not enabled.
  #
  # Absorbed from the `simp-build-helpers` gem, which is no longer maintained
  # as a separate project.
  class ReleaseMapper
    attr_accessor :do_checksums, :verbose

    # @param target_release [String] SIMP release to build (e.g., '7.X')
    # @param mappings_file  [String] path to a `release_mappings.yaml`
    # @param do_checksums   [Boolean] verify the checksums of listed ISOs
    # @param os_version     [String] version of the OS distribution being
    #   built (e.g., '9'), for ISOs identified by `.treeinfo`. Defaults to
    #   each flavor's `os_version`.
    # @param arch           [String] architecture being built (e.g.,
    #   'x86_64'), for ISOs identified by `.treeinfo`. Any, when nil.
    def initialize(target_release, mappings_file, do_checksums = false, os_version: nil, arch: nil)
      @target_release   = target_release
      @mappings_file    = mappings_file
      @release_mappings = YAML.load_file(mappings_file)
      @target_data      = get_release_mappings_for_target(@target_release, @release_mappings)
      @do_checksums     = do_checksums
      @os_version       = os_version
      @arch             = arch
      @verbose          = false
    end

    def get_release_mappings_for_target(target_release, release_mappings)
      releases    = release_mappings.fetch('simp_releases')
      target_data = releases.fetch(target_release, false)

      unless target_data
        known = releases.keys.map { |x| "  - #{x}\n" }.join

        raise SIMPBuildException,
              "'#{target_release}' is not a recognized SIMP release.\n\n" \
              "## Recognized SIMP releases:\n#{known}\n\n"
      end

      target_data
    end

    # Given a path string of files or directories, return a list of .iso files
    #   - if all paths are bad, the result is an empty array
    #   - directories are scanned for .iso files
    def sanitize_iso_list(paths_string)
      paths_string.split(':').flat_map { |path|
        if File.directory?(path)
          Dir[File.join(path, '*.iso')]
        elsif File.file?(path)
          path
        else
          []
        end
      }.sort.uniq
    end

    # Given a list of isos: see if any match the complete set of ISOs for one
    # of the target_release's flavors.  If it matches, return a Hash containing
    # the flavor and the matched ISOs.  If they didn't match any known distros,
    # return nil
    #
    # ISOs listed in the mappings file are matched first, by size (and by
    # checksum when enabled). When none match, the ISOs are identified by
    # their `.treeinfo` (see `#get_flavor_from_treeinfo`), unless checksums
    # are enabled: an ISO that isn't listed has no checksum to verify it by.
    #
    # Some of the `isos` lists might be superfluous
    def get_flavor(isos)
      get_listed_flavor(isos) || (@do_checksums ? nil : get_flavor_from_treeinfo(isos))
    end

    def autoscan_unpack_list(paths_string)
      iso_paths = sanitize_iso_list(paths_string)

      if iso_paths.empty?
        raise SIMPBuildException,
              "ERROR: No suitable ISOs found for target release '#{@target_release}' in '#{paths_string}'.\n\n" \
              "## Recognized SIMP ISOs for '#{@target_release}':\n\n#{recognized_isos}\n\n"
      end

      unpack_files = get_flavor(iso_paths)

      if unpack_files.nil?
        raise SIMPBuildException,
              "ERROR: No flavors for target release '#{@target_release}' found in '#{paths_string}'.\n\n" \
              "## Recognized SIMP ISOs for '#{@target_release}':\n\n#{recognized_isos(detailed: true)}\n\n" \
              "#{unlisted_isos_note}\n\n"
      end

      unpack_files
    end

    private

    # The flavor whose ISOs listed in the mappings file are all in `isos`,
    # matched by size, and by checksum when enabled or when sizes repeat.
    def get_listed_flavor(isos)
      iso_sizes   = isos.map { |iso| [iso, File.size(iso)] }.sort.to_h
      result      = false
      result_isos = []

      @target_data['flavors'].each do |flavor, data|
        sizes = data['isos'].map { |x| x['size'] }.sort
        next unless sizes.uniq == sizes & iso_sizes.values

        matched_isos = iso_sizes.select { |_iso, size| sizes.include?(size) }.keys
        result_isos  = matched_isos

        if @do_checksums || (sizes.uniq.size != sizes.size)
          checksums = data['isos'].map { |x| x['checksum'] }

          iso_checksums = matched_isos.to_h do |iso|
            puts "=== getting checksum of '#{iso}'" if @verbose

            [iso, `sha256sum "#{iso}"`.split(%r{ +}).first]
          end

          matched_isos = iso_checksums.select { |_iso, sum| checksums.include?(sum) }

          # The checksums did not account for every ISO this flavor expects, so
          # it is not a match.  Keep looking rather than falling through and
          # reporting the flavor with an empty ISO list.
          next unless matched_isos.values.uniq.size == checksums.uniq.size

          result      = flavor
          result_isos = matched_isos.keys.dup
          break
        end

        result = flavor
        break
      end

      return nil unless result

      @target_data['flavors'][result].merge({ 'flavor' => result, 'isos' => result_isos })
    end

    # Given a list of isos: find the one that is install media for one of the
    # target_release's flavors, going by its `.treeinfo`:
    #
    #   - the family is one SIMP builds as that flavor (e.g., Oracle Linux
    #     and AlmaLinux as `RedHat`),
    #   - the major version is that of the OS distribution being built,
    #   - the architecture is the one being built, when that is known, and
    #   - the ISO has the package repositories that its `.treeinfo` names,
    #     and is not an ISO that SIMP built.
    #
    # CentOS Stream is not RHEL-compatible, and is never matched.
    #
    # Returns the flavor's Hash with the ISO and with the `os_version`
    # (major.minor) from the `.treeinfo`, or nil when no ISO matches. Flavors
    # that need more than one ISO are never matched this way.
    #
    # @raise [SIMPBuildException] when more than one ISO matches
    def get_flavor_from_treeinfo(isos)
      media = Simp::Rake::Build::Media

      matches = isos.filter_map do |iso|
        info = media.iso_treeinfo(iso) or next
        next if info['family'].to_s.match?(%r{\ACentOS Stream}i)

        flavor = media.baseos(info['family'])
        data   = @target_data['flavors'][flavor] or next
        next unless data['isos'].size == 1

        version = info['version'].to_s.split('.')
        major   = (@os_version || data['os_version']).to_s.split('.').first
        next unless major && version.first == major
        next unless @arch.nil? || info['arch'] == @arch
        next unless media.iso_install_media?(iso, info['repositories'])

        puts "=== '#{iso}' is #{info['family']} #{info['version']} #{info['arch']} install media" if @verbose

        data.merge({ 'flavor' => flavor, 'isos' => [iso], 'os_version' => [major, version[1] || '0'].join('.') })
      end

      if matches.size > 1
        list = matches.map { |x| "  - #{x['isos'].first}\n" }.join

        raise SIMPBuildException,
              "ERROR: More than one ISO is install media for target release '#{@target_release}':\n\n#{list}\n" \
              "Give the path of the one to build from.\n\n"
      end

      matches.first
    end

    # The part of the "no flavors" error that says how ISOs that aren't in
    # the mappings file are treated
    def unlisted_isos_note
      if @do_checksums
        'Checksums are enabled, so only the listed ISOs are accepted: an ISO that is not listed has no ' \
          "checksum to verify it by.\nBuild without checksums to use other install media."
      else
        "An ISO that is not listed is recognized when its .treeinfo says it is install media for\n" \
          'one of these flavors, at the major version and architecture being built.'
      end
    end

    # Formatted list of the ISOs known for the target release, for use in error
    # messages.  When `detailed` is set, each ISO's expected size and checksum
    # are listed along with its name.
    def recognized_isos(detailed: false)
      max_iso_name_size = @target_data['flavors'].values.flat_map { |x| x['isos'] }.map { |x| x['name'].size }.max

      @target_data.fetch('flavors').map { |flavor, data|
        isos = data['isos'].map { |x|
          if detailed
            [
              "    - #{x['name'].ljust(max_iso_name_size)}",
              "       - size:     #{x['size']}",
              "       - checksum: #{x['checksum']}",
            ].join("\n")
          else
            "    - #{x['name']}"
          end
        }.join("\n")

        "  ### #{flavor}\n\n#{isos}\n\n"
      }.join
    end
  end
end
