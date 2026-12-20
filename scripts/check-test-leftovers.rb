require "securerandom"

def fixtures(run)
  # Foundation uses the Darwin user temp directory even when TMPDIR is overridden.
  temp = IO.popen(%w[/usr/bin/getconf DARWIN_USER_TEMP_DIR], &:read).strip
  abort "Cannot locate the test temp directory" unless $?.success? && File.directory?(temp)
  prefs = File.expand_path("~/Library/Preferences")
  Dir.glob([
    File.join(prefs, "{ControlTests*,AppStorageSettingsStoreTests-*,CapacityReviewSheetTests-*,ManualMachinesSectionTests.*}.plist"),
    File.join(temp, "{ControlTests*,tartelet-daemon*,SettingsTests*}"),
    "/tmp/{tartelet-tests-#{run}-*,tt-d-*,tt-h-*,tt-l-*,tt-lh-*,tt-slots-*,tt-cli-*}"
  ])
end

abort "usage: check-test-leftovers.rb command [args...]" if ARGV.empty?
run = SecureRandom.uuid.upcase
before = fixtures(run)
success = system({ "TARTELET_TEST_RUN" => run }, *ARGV)
status = $?
# Give the preferences daemon time to flush even empty domains after XCTest exits.
sleep 7
leftovers = fixtures(run) - before
leftovers.each { |path| warn "FAILED: test leftover: #{path}" }
exit(status.exitstatus || 1) unless success
exit 1 unless leftovers.empty?
puts "ok: no test leftovers"
