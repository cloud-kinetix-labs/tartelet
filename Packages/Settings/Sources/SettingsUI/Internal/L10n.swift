// swiftlint:disable all
// Generated using SwiftGen — https://github.com/SwiftGen/SwiftGen

import Foundation

// swiftlint:disable superfluous_disable_command file_length implicit_return prefer_self_in_static_references

// MARK: - Strings

// swiftlint:disable explicit_type_interface function_parameter_count identifier_name line_length
// swiftlint:disable nesting type_body_length type_name vertical_whitespace_opening_braces
internal enum L10n {
  internal enum Settings {
    /// Documentation
    internal static let documentation = L10n.tr("Localizable", "settings.documentation", fallback: "Documentation")
    /// General
    internal static let general = L10n.tr("Localizable", "settings.general", fallback: "General")
    /// GitHub
    internal static let github = L10n.tr("Localizable", "settings.github", fallback: "GitHub")
    /// Runner
    internal static let githubRunner = L10n.tr("Localizable", "settings.github_runner", fallback: "Runner")
    /// Virtual Machine
    internal static let virtualMachine = L10n.tr("Localizable", "settings.virtual_machine", fallback: "Virtual Machine")
    internal enum Capacity {
      /// Capacity Estimate
      internal static let title = L10n.tr("Localizable", "settings.capacity.title", fallback: "Capacity Estimate")
      /// Review Estimate…
      internal static let review = L10n.tr("Localizable", "settings.capacity.review", fallback: "Review Estimate…")
      /// Reading host capacity…
      internal static let reading = L10n.tr("Localizable", "settings.capacity.reading", fallback: "Reading host capacity…")
      /// Capacity can't be estimated
      internal static let unavailable = L10n.tr("Localizable", "settings.capacity.unavailable", fallback: "Capacity can't be estimated")
      /// %d macOS and %d Linux
      internal static func counts(_ p1: Int, _ p2: Int) -> String {
        return L10n.tr("Localizable", "settings.capacity.counts", p1, p2, fallback: "%d macOS and %d Linux")
      }
      /// %@ fit
      internal static func fits(_ p1: Any) -> String {
        return L10n.tr("Localizable", "settings.capacity.fits", String(describing: p1), fallback: "%@ fit")
      }
      /// %@ don't fit
      internal static func doesNotFit(_ p1: Any) -> String {
        return L10n.tr("Localizable", "settings.capacity.does_not_fit", String(describing: p1), fallback: "%@ don't fit")
      }
      /// Starts are on hold
      internal static let onHold = L10n.tr("Localizable", "settings.capacity.on_hold", fallback: "Starts are on hold")
      /// No machines are set to start
      internal static let nothingToStart = L10n.tr("Localizable", "settings.capacity.nothing_to_start", fallback: "No machines are set to start")
      /// Select a %@ template to estimate this pool.
      internal static func templateMissing(_ p1: Any) -> String {
        return L10n.tr("Localizable", "settings.capacity.template_missing", String(describing: p1), fallback: "Select a %@ template to estimate this pool.")
      }
      /// Uses %d of %d cores and %@ of %@ memory available to virtual machines.
      internal static func uses(_ p1: Int, _ p2: Int, _ p3: Any, _ p4: Any) -> String {
        return L10n.tr("Localizable", "settings.capacity.uses", p1, p2, String(describing: p3), String(describing: p4), fallback: "Uses %d of %d cores and %@ of %@ memory available to virtual machines.")
      }
      /// %@ fit.
      internal static func offer(_ p1: Any) -> String {
        return L10n.tr("Localizable", "settings.capacity.offer", String(describing: p1), fallback: "%@ fit.")
      }
      /// %d macOS can't start. %@
      internal static func macosDoesNotFit(_ p1: Int, _ p2: Any) -> String {
        return L10n.tr("Localizable", "settings.capacity.macos_does_not_fit", p1, String(describing: p2), fallback: "%d macOS can't start. %@")
      }
      /// %@ GiB
      internal static func gib(_ p1: Any) -> String {
        return L10n.tr("Localizable", "settings.capacity.gib", String(describing: p1), fallback: "%@ GiB")
      }
      /// %@ (%@)
      internal static func device(_ p1: Any, _ p2: Any) -> String {
        return L10n.tr("Localizable", "settings.capacity.device", String(describing: p1), String(describing: p2), fallback: "%@ (%@)")
      }
      /// %d cores · %@ memory · memory pressure %@
      internal static func host(_ p1: Int, _ p2: Any, _ p3: Any) -> String {
        return L10n.tr("Localizable", "settings.capacity.host", p1, String(describing: p2), String(describing: p3), fallback: "%d cores · %@ memory · memory pressure %@")
      }
      /// Reserve %@ · Other apps %@ · Running %@ · New %@
      internal static func breakdown(_ p1: Any, _ p2: Any, _ p3: Any, _ p4: Any) -> String {
        return L10n.tr("Localizable", "settings.capacity.breakdown", String(describing: p1), String(describing: p2), String(describing: p3), String(describing: p4), fallback: "Reserve %@ · Other apps %@ · Running %@ · New %@")
      }
      /// Runs out first
      internal static let firstExhausted = L10n.tr("Localizable", "settings.capacity.first_exhausted", fallback: "Runs out first")
      /// macOS
      internal static let macosCount = L10n.tr("Localizable", "settings.capacity.macos_count", fallback: "macOS")
      /// Up to %d Linux fit.
      internal static func linuxFits(_ p1: Int) -> String {
        return L10n.tr("Localizable", "settings.capacity.linux_fits", p1, fallback: "Up to %d Linux fit.")
      }
      /// Up to %d Linux fit: %@ needs %@ of %@. One more needs %@.
      internal static func linuxLimit(_ p1: Int, _ p2: Any, _ p3: Any, _ p4: Any, _ p5: Any) -> String {
        return L10n.tr("Localizable", "settings.capacity.linux_limit", p1, String(describing: p2), String(describing: p3), String(describing: p4), String(describing: p5), fallback: "Up to %d Linux fit: %@ needs %@ of %@. One more needs %@.")
      }
      /// The Linux pool allows at most %d.
      internal static func linuxPoolMaximum(_ p1: Int) -> String {
        return L10n.tr("Localizable", "settings.capacity.linux_pool_maximum", p1, fallback: "The Linux pool allows at most %d.")
      }
      /// Can't suggest a Linux count. %@
      internal static func cannotSuggest(_ p1: Any) -> String {
        return L10n.tr("Localizable", "settings.capacity.cannot_suggest", String(describing: p1), fallback: "Can't suggest a Linux count. %@")
      }
      /// Use %@
      internal static func use(_ p1: Any) -> String {
        return L10n.tr("Localizable", "settings.capacity.use", String(describing: p1), fallback: "Use %@")
      }
      /// Cancel
      internal static let cancel = L10n.tr("Localizable", "settings.capacity.cancel", fallback: "Cancel")
      internal enum Shortfall {
        /// CPU needs %d cores; the host has %d.
        internal static func cpu(_ p1: Int, _ p2: Int) -> String {
          return L10n.tr("Localizable", "settings.capacity.shortfall.cpu", p1, p2, fallback: "CPU needs %d cores; the host has %d.")
        }
        /// Memory needs %@; the host has %@.
        internal static func memory(_ p1: Any, _ p2: Any) -> String {
          return L10n.tr("Localizable", "settings.capacity.shortfall.memory", String(describing: p1), String(describing: p2), fallback: "Memory needs %@; the host has %@.")
        }
        /// macOS guests would reach %d; a host allows %d.
        internal static func macos(_ p1: Int, _ p2: Int) -> String {
          return L10n.tr("Localizable", "settings.capacity.shortfall.macos", p1, p2, fallback: "macOS guests would reach %d; a host allows %d.")
        }
        /// %@ needs %@; %@ free, %@ short.
        internal static func storage(_ p1: Any, _ p2: Any, _ p3: Any, _ p4: Any) -> String {
          return L10n.tr("Localizable", "settings.capacity.shortfall.storage", String(describing: p1), String(describing: p2), String(describing: p3), String(describing: p4), fallback: "%@ needs %@; %@ free, %@ short.")
        }
      }
      internal enum Hold {
        /// Memory pressure is %@. New starts wait until it recovers.
        internal static func pressure(_ p1: Any) -> String {
          return L10n.tr("Localizable", "settings.capacity.hold.pressure", String(describing: p1), fallback: "Memory pressure is %@. New starts wait until it recovers.")
        }
        /// The %@ volume can't be found, so storage can't be checked.
        internal static func missingVolume(_ p1: Any) -> String {
          return L10n.tr("Localizable", "settings.capacity.hold.missing_volume", String(describing: p1), fallback: "The %@ volume can't be found, so storage can't be checked.")
        }
        /// Running guests are unknown, so CPU and memory can't be checked. %@
        internal static func inventory(_ p1: Any) -> String {
          return L10n.tr("Localizable", "settings.capacity.hold.inventory", String(describing: p1), fallback: "Running guests are unknown, so CPU and memory can't be checked. %@")
        }
        /// Host capacity can't be read. %@
        internal static func snapshot(_ p1: Any) -> String {
          return L10n.tr("Localizable", "settings.capacity.hold.snapshot", String(describing: p1), fallback: "Host capacity can't be read. %@")
        }
      }
      internal enum Pressure {
        /// normal
        internal static let normal = L10n.tr("Localizable", "settings.capacity.pressure.normal", fallback: "normal")
        /// warning
        internal static let warning = L10n.tr("Localizable", "settings.capacity.pressure.warning", fallback: "warning")
        /// critical
        internal static let critical = L10n.tr("Localizable", "settings.capacity.pressure.critical", fallback: "critical")
      }
      internal enum Role {
        /// VM library
        internal static let virtualMachines = L10n.tr("Localizable", "settings.capacity.role.virtual_machines", fallback: "VM library")
        /// Tart cache
        internal static let cache = L10n.tr("Localizable", "settings.capacity.role.cache", fallback: "Tart cache")
        /// startup drive
        internal static let startup = L10n.tr("Localizable", "settings.capacity.role.startup", fallback: "startup drive")
      }
      internal enum Tab {
        /// Overview
        internal static let overview = L10n.tr("Localizable", "settings.capacity.tab.overview", fallback: "Overview")
        /// Memory & Swap
        internal static let memory = L10n.tr("Localizable", "settings.capacity.tab.memory", fallback: "Memory & Swap")
        /// VM Storage
        internal static let storage = L10n.tr("Localizable", "settings.capacity.tab.storage", fallback: "VM Storage")
      }
      internal enum Host {
        /// %d running guests from other apps
        internal static func external(_ p1: Int) -> String {
          return L10n.tr("Localizable", "settings.capacity.host.external", p1, fallback: "%d running guests from other apps")
        }
      }
      internal enum Column {
        /// Resource
        internal static let resource = L10n.tr("Localizable", "settings.capacity.column.resource", fallback: "Resource")
        /// Needed
        internal static let needed = L10n.tr("Localizable", "settings.capacity.column.needed", fallback: "Needed")
        /// Available
        internal static let available = L10n.tr("Localizable", "settings.capacity.column.available", fallback: "Available")
        /// Remaining
        internal static let remaining = L10n.tr("Localizable", "settings.capacity.column.remaining", fallback: "Remaining")
      }
      internal enum Resource {
        /// CPU cores
        internal static let cpu = L10n.tr("Localizable", "settings.capacity.resource.cpu", fallback: "CPU cores")
        /// Memory
        internal static let memory = L10n.tr("Localizable", "settings.capacity.resource.memory", fallback: "Memory")
        /// macOS guests
        internal static let macos = L10n.tr("Localizable", "settings.capacity.resource.macos", fallback: "macOS guests")
      }
      internal enum Overview {
        /// The same check runs again before every start, so an estimate never starts or admits a guest on its own.
        internal static let footer = L10n.tr("Localizable", "settings.capacity.overview.footer", fallback: "The same check runs again before every start, so an estimate never starts or admits a guest on its own.")
      }
      internal enum Memory {
        /// Memory
        internal static let section = L10n.tr("Localizable", "settings.capacity.memory.section", fallback: "Memory")
        /// Physical memory
        internal static let physical = L10n.tr("Localizable", "settings.capacity.memory.physical", fallback: "Physical memory")
        /// Host reserve
        internal static let reserve = L10n.tr("Localizable", "settings.capacity.memory.reserve", fallback: "Host reserve")
        /// Conservative VM budget
        internal static let budget = L10n.tr("Localizable", "settings.capacity.memory.budget", fallback: "Conservative VM budget")
        /// Guests need
        internal static let guests = L10n.tr("Localizable", "settings.capacity.memory.guests", fallback: "Guests need")
        /// Swap
        internal static let swap = L10n.tr("Localizable", "settings.capacity.memory.swap", fallback: "Swap")
        /// Swap in use now
        internal static let swapUsed = L10n.tr("Localizable", "settings.capacity.memory.swap_used", fallback: "Swap in use now")
        /// Allowance for further swap growth
        internal static let swapGrowth = L10n.tr("Localizable", "settings.capacity.memory.swap_growth", fallback: "Allowance for further swap growth")
        /// Free space kept for macOS
        internal static let startupHeadroom = L10n.tr("Localizable", "settings.capacity.memory.startup_headroom", fallback: "Free space kept for macOS")
        /// Free on the startup drive
        internal static let startupFree = L10n.tr("Localizable", "settings.capacity.memory.startup_free", fallback: "Free on the startup drive")
        /// Unknown
        internal static let unknown = L10n.tr("Localizable", "settings.capacity.memory.unknown", fallback: "Unknown")
        /// macOS manages swap. Tartelet never sets or reserves a swap file. Free space already reflects swap in use; the growth allowance is a suggestion, not a measurement.
        internal static let swapFooter = L10n.tr("Localizable", "settings.capacity.memory.swap_footer", fallback: "macOS manages swap. Tartelet never sets or reserves a swap file. Free space already reflects swap in use; the growth allowance is a suggestion, not a measurement.")
        /// Overcommit Examples
        internal static let scenarios = L10n.tr("Localizable", "settings.capacity.memory.scenarios", fallback: "Overcommit Examples")
        /// Conservative
        internal static let conservative = L10n.tr("Localizable", "settings.capacity.memory.conservative", fallback: "Conservative")
        /// %d%% overcommit
        internal static func overcommit(_ p1: Int) -> String {
          return L10n.tr("Localizable", "settings.capacity.memory.overcommit", p1, fallback: "%d%% overcommit")
        }
        /// %@ for VMs · %@ on the startup drive
        internal static func scenarioDetail(_ p1: Any, _ p2: Any) -> String {
          return L10n.tr("Localizable", "settings.capacity.memory.scenario_detail", String(describing: p1), String(describing: p2), fallback: "%@ for VMs · %@ on the startup drive")
        }
        /// Used for starts
        internal static let used = L10n.tr("Localizable", "settings.capacity.memory.used", fallback: "Used for starts")
        /// Untested
        internal static let untested = L10n.tr("Localizable", "settings.capacity.memory.untested", fallback: "Untested")
        /// Only the conservative budget admits guests or suggests counts. Higher overcommit is untested and never overrides a start check.
        internal static let scenariosFooter = L10n.tr("Localizable", "settings.capacity.memory.scenarios_footer", fallback: "Only the conservative budget admits guests or suggests counts. Higher overcommit is untested and never overrides a start check.")
      }
      internal enum Storage {
        /// Incremental Growth
        internal static let growth = L10n.tr("Localizable", "settings.capacity.storage.growth", fallback: "Incremental Growth")
        /// %@ guests
        internal static func pool(_ p1: Any) -> String {
          return L10n.tr("Localizable", "settings.capacity.storage.pool", String(describing: p1), fallback: "%@ guests")
        }
        /// Shared Tart cache
        internal static let cache = L10n.tr("Localizable", "settings.capacity.storage.cache", fallback: "Shared Tart cache")
        /// Held free for cleanup
        internal static let heldFree = L10n.tr("Localizable", "settings.capacity.storage.held_free", fallback: "Held free for cleanup")
        /// VM library total
        internal static let vmTotal = L10n.tr("Localizable", "settings.capacity.storage.vm_total", fallback: "VM library total")
        /// Startup Drive
        internal static let startup = L10n.tr("Localizable", "settings.capacity.storage.startup", fallback: "Startup Drive")
        /// System headroom
        internal static let startupHeadroom = L10n.tr("Localizable", "settings.capacity.storage.startup_headroom", fallback: "System headroom")
        /// Further swap growth
        internal static let swap = L10n.tr("Localizable", "settings.capacity.storage.swap", fallback: "Further swap growth")
        /// Startup total
        internal static let startupTotal = L10n.tr("Localizable", "settings.capacity.storage.startup_total", fallback: "Startup total")
        /// Backing Storage
        internal static let backing = L10n.tr("Localizable", "settings.capacity.storage.backing", fallback: "Backing Storage")
        /// The VM library and the startup drive share %@, so their demands add up.
        internal static func shared(_ p1: Any) -> String {
          return L10n.tr("Localizable", "settings.capacity.storage.shared", String(describing: p1), fallback: "The VM library and the startup drive share %@, so their demands add up.")
        }
        /// The VM library and the startup drive are separate, so each is checked on its own.
        internal static let separate = L10n.tr("Localizable", "settings.capacity.storage.separate", fallback: "The VM library and the startup drive are separate, so each is checked on its own.")
        /// Growth per guest is a conservative budget, not measured on this host. Installed images, swap and running guests' writes already reduced free space.
        internal static let footer = L10n.tr("Localizable", "settings.capacity.storage.footer", fallback: "Growth per guest is a conservative budget, not measured on this host. Installed images, swap and running guests' writes already reduced free space.")
        /// %d running guests are charged their whole budget because their growth so far isn't measured.
        internal static func unmeasured(_ p1: Int) -> String {
          return L10n.tr("Localizable", "settings.capacity.storage.unmeasured", p1, fallback: "%d running guests are charged their whole budget because their growth so far isn't measured.")
        }
        /// Storage can't be estimated. %@
        internal static func missing(_ p1: Any) -> String {
          return L10n.tr("Localizable", "settings.capacity.storage.missing", String(describing: p1), fallback: "Storage can't be estimated. %@")
        }
      }
    }
    internal enum Documentation {
      /// Find articles on getting started with Tartelet and advanced topics in the documentation.
      internal static let introduction = L10n.tr("Localizable", "settings.documentation.introduction", fallback: "Find articles on getting started with Tartelet and advanced topics in the documentation.")
      /// Open Documentation
      internal static let openDocumentation = L10n.tr("Localizable", "settings.documentation.open_documentation", fallback: "Open Documentation")
    }
    internal enum General {
      /// Show App In
      internal static let applicationUiMode = L10n.tr("Localizable", "settings.general.application_ui_mode", fallback: "Show App In")
      /// Export Logs...
      internal static let exportLogs = L10n.tr("Localizable", "settings.general.export_logs", fallback: "Export Logs...")
      internal enum ApplicationUiMode {
        /// Dock
        internal static let dock = L10n.tr("Localizable", "settings.general.application_ui_mode.dock", fallback: "Dock")
        /// Dock and Menu Bar
        internal static let dockAndMenuBar = L10n.tr("Localizable", "settings.general.application_ui_mode.dock_and_menu_bar", fallback: "Dock and Menu Bar")
        /// Menu Bar
        internal static let menuBar = L10n.tr("Localizable", "settings.general.application_ui_mode.menu_bar", fallback: "Menu Bar")
      }
    }
    internal enum Github {
      /// App ID
      internal static let appId = L10n.tr("Localizable", "settings.github.app_id", fallback: "App ID")
      /// Create GitHub App
      internal static let createApp = L10n.tr("Localizable", "settings.github.create_app", fallback: "Create GitHub App")
      /// Organization Name
      internal static let organizationName = L10n.tr("Localizable", "settings.github.organization_name", fallback: "Organization Name")
      /// Owner Name
      internal static let ownerName = L10n.tr("Localizable", "settings.github.owner_name", fallback: "Owner Name")
      /// Private Key (PEM)
      internal static let privateKey = L10n.tr("Localizable", "settings.github.private_key", fallback: "Private Key (PEM)")
      /// Repository Name
      internal static let repositoryName = L10n.tr("Localizable", "settings.github.repository_name", fallback: "Repository Name")
      /// Runner Scope
      internal static let runnerScope = L10n.tr("Localizable", "settings.github.runner_scope", fallback: "Runner Scope")
      internal enum OrganizationName {
        /// Acme Coorporation
        internal static let prompt = L10n.tr("Localizable", "settings.github.organization_name.prompt", fallback: "Acme Coorporation")
      }
      internal enum OwnerName {
        /// johnappleseed
        internal static let prompt = L10n.tr("Localizable", "settings.github.owner_name.prompt", fallback: "johnappleseed")
      }
      internal enum PrivateKey {
        /// Select a private key (PEM)
        internal static let placeholder = L10n.tr("Localizable", "settings.github.private_key.placeholder", fallback: "Select a private key (PEM)")
        /// Select File
        internal static let selectFile = L10n.tr("Localizable", "settings.github.private_key.select_file", fallback: "Select File")
        internal enum Scopes {
          /// The private key must have these scopes set:
          /// ✔ Organization: Self-hosted runners (Read and write)
          internal static let organization = L10n.tr("Localizable", "settings.github.private_key.scopes.organization", fallback: "The private key must have these scopes set:\n✔ Organization: Self-hosted runners (Read and write)")
          /// The private key must have these scopes set:
          /// ✔ Repository: Administration (Read and write)
          /// ✔ Repository: Metadata (Read-only)
          internal static let repository = L10n.tr("Localizable", "settings.github.private_key.scopes.repository", fallback: "The private key must have these scopes set:\n✔ Repository: Administration (Read and write)\n✔ Repository: Metadata (Read-only)")
        }
      }
      internal enum RepositoryName {
        /// hello-world
        internal static let prompt = L10n.tr("Localizable", "settings.github.repository_name.prompt", fallback: "hello-world")
      }
    }
    internal enum GithubRunner {
      /// Pool
      internal static let pool = L10n.tr("Localizable", "settings.github_runner.pool", fallback: "Pool")
      /// Disable runner auto-update
      internal static let disableUpdates = L10n.tr("Localizable", "settings.github_runner.disableUpdates", fallback: "Disable runner auto-update")
      /// Group
      internal static let group = L10n.tr("Localizable", "settings.github_runner.group", fallback: "Group")
      /// Labels
      internal static let labels = L10n.tr("Localizable", "settings.github_runner.labels", fallback: "Labels")
      /// Name
      internal static let name = L10n.tr("Localizable", "settings.github_runner.name", fallback: "Name")
      internal enum DisableUpdates {
        /// This is meant to be used when a fixed version is pre-installed, otherwise Tartelet will install the latest version when the VM starts.
        internal static let subtitle = L10n.tr("Localizable", "settings.github_runner.disableUpdates.subtitle", fallback: "This is meant to be used when a fixed version is pre-installed, otherwise Tartelet will install the latest version when the VM starts.")
      }
      internal enum Group {
        /// acme
        internal static let prompt = L10n.tr("Localizable", "settings.github_runner.group.prompt", fallback: "acme")
      }
      internal static let disableDefaultLabels = L10n.tr("Localizable", "settings.github_runner.disableDefaultLabels", fallback: "Disable default labels")
      internal enum Labels {
        /// Comma-separated list of labels.
        internal static let footer = L10n.tr("Localizable", "settings.github_runner.labels.footer", fallback: "Comma-separated list of labels.")
        /// comma,separated,list
        internal static let prompt = L10n.tr("Localizable", "settings.github_runner.labels.prompt", fallback: "comma,separated,list")
      }
      internal enum Name {
        /// Base name for runners.
        internal static let footer = L10n.tr("Localizable", "settings.github_runner.name.footer", fallback: "Base name for runners.")
        /// Optional custom name, e.g., My CI Runner
        internal static let prompt = L10n.tr("Localizable", "settings.github_runner.name.prompt", fallback: "Optional custom name, e.g., My CI Runner")
      }
    }
    internal enum RunnerScope {
      /// Organization
      internal static let organization = L10n.tr("Localizable", "settings.runner_scope.organization", fallback: "Organization")
      /// Repository
      internal static let repository = L10n.tr("Localizable", "settings.runner_scope.repository", fallback: "Repository")
    }
    internal enum VirtualMachine {
      /// Number of Machines
      internal static let count = L10n.tr("Localizable", "settings.virtual_machine.count", fallback: "Number of Machines")
      /// Use the Tart CLI to create a virtual machine.
      internal static let noVirtualMachinesAvailable = L10n.tr("Localizable", "settings.virtual_machine.no_virtual_machines_available", fallback: "Use the Tart CLI to create a virtual machine.")
      /// SSH
      internal static let ssh = L10n.tr("Localizable", "settings.virtual_machine.ssh", fallback: "SSH")
      /// Start Virtual Machines on App Launch
      internal static let startVirtualMachinesOnAppLaunch = L10n.tr("Localizable", "settings.virtual_machine.start_virtual_machines_on_app_launch", fallback: "Start Virtual Machines on App Launch")
      /// Tart Home
      internal static let tartHome = L10n.tr("Localizable", "settings.virtual_machine.tart_home", fallback: "Tart Home")
      /// Unknown
      internal static let unknown = L10n.tr("Localizable", "settings.virtual_machine.unknown", fallback: "Unknown")
      internal enum Count {
        /// Each pool starts with its saved number of machines the next time it starts. ...
        internal static let footer = L10n.tr("Localizable", "settings.virtual_machine.count.footer", fallback: "Each pool starts with its saved number of machines the next time it starts. A start the host cannot fit waits until it can; the saved number never changes on its own.")
        /// None
        internal static let zero = L10n.tr("Localizable", "settings.virtual_machine.count.zero", fallback: "None")
        /// One
        internal static let one = L10n.tr("Localizable", "settings.virtual_machine.count.one", fallback: "One")
        /// Two
        internal static let two = L10n.tr("Localizable", "settings.virtual_machine.count.two", fallback: "Two")
      }
      internal enum Ssh {
        /// The credentials are used to SSH into the virtual machine to configure it to start the GitHub Actions runner. Make sure "Remote Login" is enabled in the virtual machine.
        internal static let footer = L10n.tr("Localizable", "settings.virtual_machine.ssh.footer", fallback: "The credentials are used to SSH into the virtual machine to configure it to start the GitHub Actions runner. Make sure \"Remote Login\" is enabled in the virtual machine.")
        /// Password
        internal static let password = L10n.tr("Localizable", "settings.virtual_machine.ssh.password", fallback: "Password")
        /// Username
        internal static let username = L10n.tr("Localizable", "settings.virtual_machine.ssh.username", fallback: "Username")
        internal enum Username {
          /// runner
          internal static let placeholder = L10n.tr("Localizable", "settings.virtual_machine.ssh.username.placeholder", fallback: "runner")
        }
      }
      internal enum TartHome {
        /// Folder
        internal static let folder = L10n.tr("Localizable", "settings.virtual_machine.tart_home.folder", fallback: "Folder")
        /// Folder to find virtual machine images in. This will be passed as the TART_HOME environment variable when Tartelet invokes Tart.
        internal static let footer = L10n.tr("Localizable", "settings.virtual_machine.tart_home.footer", fallback: "Folder to find virtual machine images in. This will be passed as the TART_HOME environment variable when Tartelet invokes Tart.")
        /// ~/.tart
        internal static let placeholder = L10n.tr("Localizable", "settings.virtual_machine.tart_home.placeholder", fallback: "~/.tart")
        /// Reset to Default
        internal static let resetToDefault = L10n.tr("Localizable", "settings.virtual_machine.tart_home.reset_to_default", fallback: "Reset to Default")
        /// Select Folder
        internal static let selectFolder = L10n.tr("Localizable", "settings.virtual_machine.tart_home.select_folder", fallback: "Select Folder")
      }
    }
  }
}
// swiftlint:enable explicit_type_interface function_parameter_count identifier_name line_length
// swiftlint:enable nesting type_body_length type_name vertical_whitespace_opening_braces

// MARK: - Implementation Details

extension L10n {
  private static func tr(_ table: String, _ key: String, _ args: CVarArg..., fallback value: String) -> String {
    let format = BundleToken.bundle.localizedString(forKey: key, value: value, table: table)
    return String(format: format, locale: Locale.current, arguments: args)
  }
}

// swiftlint:disable convenience_type
private final class BundleToken {
  static let bundle: Bundle = {
    #if SWIFT_PACKAGE
    return Bundle.module
    #else
    return Bundle(for: BundleToken.self)
    #endif
  }()
}
// swiftlint:enable convenience_type
