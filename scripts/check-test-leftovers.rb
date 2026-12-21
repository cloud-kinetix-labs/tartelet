require "fileutils"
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
    patterns << File.join(temp, "{ControlTests*,tartelet-daemon*,tartelet-hook-*,tartelet-bundle-*}")
    patterns << "/tmp/tt-*"
  when "Settings"
    patterns << File.join(prefs, "{AppStorageSettingsStoreTests-*,CapacityReviewSheetTests-*,ManualMachinesSectionTests.*}.plist")
    patterns << File.join(temp, "SettingsTests*")
  else
    abort "No fixture check defined for #{package}"
  end
  patterns
end

def remove_workspace(path, run)
  return unless path.match?(%r{\A/tmp/tartelet-tests-#{Regexp.escape(run)}-[1-9]\d*\z})

  attempts = 0
  begin
    stat = File.lstat(path)
    return unless stat.directory? && stat.owned?

    FileUtils.remove_entry_secure(path)
  rescue Errno::ENOENT
    # The worker's pipe cleaner won the race.
  rescue Errno::ENOTEMPTY
    raise if (attempts += 1) >= 3

    sleep 0.1
    retry
  end
end

package = ARGV.shift or abort "usage: check-test-leftovers.rb package-path [swift test options...]"
run = SecureRandom.uuid.upcase
patterns = fixture_patterns(package, run)
before = Dir.glob(patterns)
pid = interrupted = nil
%w[HUP INT TERM].each do |signal|
  Signal.trap(signal) do
    interrupted = signal
    begin
      Process.kill(signal, pid) if pid
    rescue Errno::ESRCH
      # The child has already exited.
    end
  end
end

begin
  pid = Process.spawn({ "TARTELET_TEST_RUN" => run }, "swift", "test", "--package-path", package, *ARGV)
  _, status = Process.wait2(pid)
  pid = nil
  # Give the preferences daemon time to flush even empty domains after XCTest exits.
  sleep 7 unless interrupted || status.signaled?
  leftovers = Dir.glob(patterns) - before
  leftovers.each { |path| warn "FAILED: test leftover: #{path}" }
ensure
  # Only the wrapper survives when both the worker and its pipe cleaner are killed.
  (Dir.glob("/tmp/tartelet-tests-#{run}-*") - before).each { |path| remove_workspace(path, run) }
end
exit(128 + Signal.list.fetch(interrupted)) if interrupted
exit(status.exitstatus || 1) unless status.success?
exit 1 unless leftovers.empty?
puts "ok: no test leftovers"
