require "securerandom"

def fixture_patterns(package, run)
  # Foundation uses the Darwin user temp directory even when TMPDIR is overridden.
  temp = IO.popen(%w[/usr/bin/getconf DARWIN_USER_TEMP_DIR], &:read).strip
  abort "Cannot locate the test temp directory" unless $?.success? && File.directory?(temp)
  prefs = File.expand_path("~/Library/Preferences")
  patterns = ["/tmp/tartelet-tests-#{run}-*"]
  case File.basename(package)
  when "Control"
    patterns << File.join(prefs, "ControlTests*.plist")
    patterns << File.join(temp, "{ControlTests*,tartelet-daemon*}")
    patterns << "/tmp/{tt-d-*,tt-h-*,tt-l-*,tt-lh-*,tt-slots-*,tt-cli-*}"
  when "Settings"
    patterns << File.join(prefs, "{AppStorageSettingsStoreTests-*,CapacityReviewSheetTests-*,ManualMachinesSectionTests.*}.plist")
    patterns << File.join(temp, "SettingsTests*")
  else
    abort "No fixture check defined for #{package}"
  end
  patterns
end

package = ARGV.shift or abort "usage: check-test-leftovers.rb package-path [swift test options...]"
run = SecureRandom.uuid.upcase
patterns = fixture_patterns(package, run)
before = Dir.glob(patterns)
success = system({ "TARTELET_TEST_RUN" => run }, "swift", "test", "--package-path", package, *ARGV)
status = $?
# Give the preferences daemon time to flush even empty domains after XCTest exits.
sleep 7
leftovers = Dir.glob(patterns) - before
leftovers.each { |path| warn "FAILED: test leftover: #{path}" }
exit(status.exitstatus || 1) unless success
exit 1 unless leftovers.empty?
puts "ok: no test leftovers"
