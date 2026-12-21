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
      /// Best fit: %@.
      internal static func bestFit(_ p1: Any) -> String {
        return L10n.tr("Localizable", "settings.capacity.best_fit", String(describing: p1), fallback: "Best fit: %@.")
      }
      /// Cancel
      internal static let cancel = L10n.tr("Localizable", "settings.capacity.cancel", fallback: "Cancel")
      /// Can't suggest a Linux count. %@
      internal static func cannotSuggest(_ p1: Any) -> String {
        return L10n.tr("Localizable", "settings.capacity.cannot_suggest", String(describing: p1), fallback: "Can't suggest a Linux count. %@")
      }
      /// Close
      internal static let close = L10n.tr("Localizable", "settings.capacity.close", fallback: "Close")
      /// %d macOS and %d Linux
      internal static func counts(_ p1: Int, _ p2: Int) -> String {
        return L10n.tr("Localizable", "settings.capacity.counts", p1, p2, fallback: "%d macOS and %d Linux")
      }
      /// %@ don't fit
      internal static func doesNotFit(_ p1: Any) -> String {
        return L10n.tr("Localizable", "settings.capacity.does_not_fit", String(describing: p1), fallback: "%@ don't fit")
      }
      /// Runs out first
      internal static let firstExhausted = L10n.tr("Localizable", "settings.capacity.first_exhausted", fallback: "Runs out first")
      /// %@ fit
      internal static func fits(_ p1: Any) -> String {
        return L10n.tr("Localizable", "settings.capacity.fits", String(describing: p1), fallback: "%@ fit")
      }
      /// %@ free on the %@
      internal static func free(_ p1: Any, _ p2: Any) -> String {
        return L10n.tr("Localizable", "settings.capacity.free", String(describing: p1), String(describing: p2), fallback: "%@ free on the %@")
      }
      /// %@ GiB
      internal static func gib(_ p1: Any) -> String {
        return L10n.tr("Localizable", "settings.capacity.gib", String(describing: p1), fallback: "%@ GiB")
      }
      /// Guests now use %d of %d cores and %@ of %@ memory
      internal static func guestsUse(_ p1: Int, _ p2: Int, _ p3: Any, _ p4: Any) -> String {
        return L10n.tr("Localizable", "settings.capacity.guests_use", p1, p2, String(describing: p3), String(describing: p4), fallback: "Guests now use %d of %d cores and %@ of %@ memory")
      }
      /// %d cores · %@ memory · memory pressure %@
      internal static func host(_ p1: Int, _ p2: Any, _ p3: Any) -> String {
        return L10n.tr("Localizable", "settings.capacity.host", p1, String(describing: p2), String(describing: p3), fallback: "%d cores · %@ memory · memory pressure %@")
      }
      /// macOS
      internal static let macosCount = L10n.tr("Localizable", "settings.capacity.macos_count", fallback: "macOS")
      /// The macOS count doesn't fit. %@
      internal static func macosDoesNotFit(_ p1: Any) -> String {
        return L10n.tr("Localizable", "settings.capacity.macos_does_not_fit", String(describing: p1), fallback: "The macOS count doesn't fit. %@")
      }
      /// Select a template to see how many guests fit.
      internal static let noTemplate = L10n.tr("Localizable", "settings.capacity.no_template", fallback: "Select a template to see how many guests fit.")
      /// No machines are set to start
      internal static let nothingToStart = L10n.tr("Localizable", "settings.capacity.nothing_to_start", fallback: "No machines are set to start")
      /// %@ fit.
      internal static func offer(_ p1: Any) -> String {
        return L10n.tr("Localizable", "settings.capacity.offer", String(describing: p1), fallback: "%@ fit.")
      }
      /// Starts are on hold
      internal static let onHold = L10n.tr("Localizable", "settings.capacity.on_hold", fallback: "Starts are on hold")
      /// Reading host capacity…
      internal static let reading = L10n.tr("Localizable", "settings.capacity.reading", fallback: "Reading host capacity…")
      /// Review Estimate…
      internal static let review = L10n.tr("Localizable", "settings.capacity.review", fallback: "Review Estimate…")
      /// Select a %@ template to estimate this pool.
      internal static func templateMissing(_ p1: Any) -> String {
        return L10n.tr("Localizable", "settings.capacity.template_missing", String(describing: p1), fallback: "Select a %@ template to estimate this pool.")
      }
      /// Capacity Estimate
      internal static let title = L10n.tr("Localizable", "settings.capacity.title", fallback: "Capacity Estimate")
      /// Capacity can't be estimated
      internal static let unavailable = L10n.tr("Localizable", "settings.capacity.unavailable", fallback: "Capacity can't be estimated")
      /// Use %@
      internal static func use(_ p1: Any) -> String {
        return L10n.tr("Localizable", "settings.capacity.use", String(describing: p1), fallback: "Use %@")
      }
      /// Uses %d of %d cores and %@ of %@ memory.
      internal static func uses(_ p1: Int, _ p2: Int, _ p3: Any, _ p4: Any) -> String {
        return L10n.tr("Localizable", "settings.capacity.uses", p1, p2, String(describing: p3), String(describing: p4), fallback: "Uses %d of %d cores and %@ of %@ memory.")
      }
      internal enum Column {
        /// Available
        internal static let available = L10n.tr("Localizable", "settings.capacity.column.available", fallback: "Available")
        /// Needed
        internal static let needed = L10n.tr("Localizable", "settings.capacity.column.needed", fallback: "Needed")
        /// Remaining
        internal static let remaining = L10n.tr("Localizable", "settings.capacity.column.remaining", fallback: "Remaining")
        /// Resource
        internal static let resource = L10n.tr("Localizable", "settings.capacity.column.resource", fallback: "Resource")
      }
      internal enum Drive {
        /// Tart cache drive
        internal static let cache = L10n.tr("Localizable", "settings.capacity.drive.cache", fallback: "Tart cache drive")
        /// shared drive
        internal static let shared = L10n.tr("Localizable", "settings.capacity.drive.shared", fallback: "shared drive")
        /// startup drive
        internal static let startup = L10n.tr("Localizable", "settings.capacity.drive.startup", fallback: "startup drive")
        /// VM drive
        internal static let virtualMachines = L10n.tr("Localizable", "settings.capacity.drive.virtual_machines", fallback: "VM drive")
      }
      internal enum Hold {
        /// Running guests are unknown, so CPU and memory can't be checked. %@
        internal static func inventory(_ p1: Any) -> String {
          return L10n.tr("Localizable", "settings.capacity.hold.inventory", String(describing: p1), fallback: "Running guests are unknown, so CPU and memory can't be checked. %@")
        }
        /// The %@ volume can't be found, so storage can't be checked.
        internal static func missingVolume(_ p1: Any) -> String {
          return L10n.tr("Localizable", "settings.capacity.hold.missing_volume", String(describing: p1), fallback: "The %@ volume can't be found, so storage can't be checked.")
        }
        /// Memory pressure is %@. New starts wait until it recovers.
        internal static func pressure(_ p1: Any) -> String {
          return L10n.tr("Localizable", "settings.capacity.hold.pressure", String(describing: p1), fallback: "Memory pressure is %@. New starts wait until it recovers.")
        }
        /// Host capacity can't be read. %@
        internal static func snapshot(_ p1: Any) -> String {
          return L10n.tr("Localizable", "settings.capacity.hold.snapshot", String(describing: p1), fallback: "Host capacity can't be read. %@")
        }
      }
      internal enum Host {
        /// guests from other apps: %d
        internal static func external(_ p1: Int) -> String {
          return L10n.tr("Localizable", "settings.capacity.host.external", p1, fallback: "guests from other apps: %d")
        }
      }
      internal enum Memory {
        /// Memory for virtual machines
        internal static let budget = L10n.tr("Localizable", "settings.capacity.memory.budget", fallback: "Memory for virtual machines")
        /// %@ of %@ after the host reserve
        internal static func budgetValue(_ p1: Any, _ p2: Any) -> String {
          return L10n.tr("Localizable", "settings.capacity.memory.budget_value", String(describing: p1), String(describing: p2), fallback: "%@ of %@ after the host reserve")
        }
        /// Conservative
        internal static let conservative = L10n.tr("Localizable", "settings.capacity.memory.conservative", fallback: "Conservative")
        /// Guests need
        internal static let guests = L10n.tr("Localizable", "settings.capacity.memory.guests", fallback: "Guests need")
        /// %@ of %@ free
        internal static func ofFree(_ p1: Any, _ p2: Any) -> String {
          return L10n.tr("Localizable", "settings.capacity.memory.of_free", String(describing: p1), String(describing: p2), fallback: "%@ of %@ free")
        }
        /// %d%% overcommit
        internal static func overcommit(_ p1: Int) -> String {
          return L10n.tr("Localizable", "settings.capacity.memory.overcommit", p1, fallback: "%d%% overcommit")
        }
        /// %@ for VMs · %@ on the startup drive
        internal static func scenarioDetail(_ p1: Any, _ p2: Any) -> String {
          return L10n.tr("Localizable", "settings.capacity.memory.scenario_detail", String(describing: p1), String(describing: p2), fallback: "%@ for VMs · %@ on the startup drive")
        }
        /// Overcommit Examples
        internal static let scenarios = L10n.tr("Localizable", "settings.capacity.memory.scenarios", fallback: "Overcommit Examples")
        /// Only the conservative budget admits guests or suggests counts. Higher overcommit is untested.
        internal static let scenariosFooter = L10n.tr("Localizable", "settings.capacity.memory.scenarios_footer", fallback: "Only the conservative budget admits guests or suggests counts. Higher overcommit is untested.")
        /// Memory
        internal static let section = L10n.tr("Localizable", "settings.capacity.memory.section", fallback: "Memory")
        /// Startup drive needs (conservative)
        internal static let startupNeed = L10n.tr("Localizable", "settings.capacity.memory.startup_need", fallback: "Startup drive needs (conservative)")
        /// Swap
        internal static let swap = L10n.tr("Localizable", "settings.capacity.memory.swap", fallback: "Swap")
        /// macOS manages swap; Tartelet never sets or reserves it. Free space already includes swap in use.
        internal static let swapFooter = L10n.tr("Localizable", "settings.capacity.memory.swap_footer", fallback: "macOS manages swap; Tartelet never sets or reserves it. Free space already includes swap in use.")
        /// Allowance for further growth
        internal static let swapGrowth = L10n.tr("Localizable", "settings.capacity.memory.swap_growth", fallback: "Allowance for further growth")
        /// Swap in use now
        internal static let swapUsed = L10n.tr("Localizable", "settings.capacity.memory.swap_used", fallback: "Swap in use now")
        /// Unknown
        internal static let unknown = L10n.tr("Localizable", "settings.capacity.memory.unknown", fallback: "Unknown")
        /// Untested
        internal static let untested = L10n.tr("Localizable", "settings.capacity.memory.untested", fallback: "Untested")
        /// Used for starts
        internal static let used = L10n.tr("Localizable", "settings.capacity.memory.used", fallback: "Used for starts")
      }
      internal enum Next {
        /// Another Linux guest would need %d CPU cores; the host has %d.
        internal static func cpu(_ p1: Int, _ p2: Int) -> String {
          return L10n.tr("Localizable", "settings.capacity.next.cpu", p1, p2, fallback: "Another Linux guest would need %d CPU cores; the host has %d.")
        }
        /// Another Linux guest would need %@ of memory; the host has %@.
        internal static func memory(_ p1: Any, _ p2: Any) -> String {
          return L10n.tr("Localizable", "settings.capacity.next.memory", String(describing: p1), String(describing: p2), fallback: "Another Linux guest would need %@ of memory; the host has %@.")
        }
        /// That is the Linux pool's maximum.
        internal static let poolMaximum = L10n.tr("Localizable", "settings.capacity.next.pool_maximum", fallback: "That is the Linux pool's maximum.")
        /// It needs %@ of the %@ free on the %@; another Linux guest would need %@.
        internal static func storage(_ p1: Any, _ p2: Any, _ p3: Any, _ p4: Any) -> String {
          return L10n.tr("Localizable", "settings.capacity.next.storage", String(describing: p1), String(describing: p2), String(describing: p3), String(describing: p4), fallback: "It needs %@ of the %@ free on the %@; another Linux guest would need %@.")
        }
      }
      internal enum Overview {
        /// The same check runs again before every start. An estimate never starts a guest.
        internal static let footer = L10n.tr("Localizable", "settings.capacity.overview.footer", fallback: "The same check runs again before every start. An estimate never starts a guest.")
      }
      internal enum Part {
        /// other apps %@
        internal static func external(_ p1: Any) -> String {
          return L10n.tr("Localizable", "settings.capacity.part.external", String(describing: p1), fallback: "other apps %@")
        }
        /// new %@
        internal static func new(_ p1: Any) -> String {
          return L10n.tr("Localizable", "settings.capacity.part.new", String(describing: p1), fallback: "new %@")
        }
        /// host reserve %@
        internal static func reserve(_ p1: Any) -> String {
          return L10n.tr("Localizable", "settings.capacity.part.reserve", String(describing: p1), fallback: "host reserve %@")
        }
        /// running %@
        internal static func running(_ p1: Any) -> String {
          return L10n.tr("Localizable", "settings.capacity.part.running", String(describing: p1), fallback: "running %@")
        }
      }
      internal enum Pools {
        /// %@ machines
        internal static func count(_ p1: Any) -> String {
          return L10n.tr("Localizable", "settings.capacity.pools.count", String(describing: p1), fallback: "%@ machines")
        }
        /// Refresh Templates
        internal static let refresh = L10n.tr("Localizable", "settings.capacity.pools.refresh", fallback: "Refresh Templates")
        /// SSH…
        internal static let ssh = L10n.tr("Localizable", "settings.capacity.pools.ssh", fallback: "SSH…")
        /// %@ SSH login
        internal static func sshLabel(_ p1: Any) -> String {
          return L10n.tr("Localizable", "settings.capacity.pools.ssh_label", String(describing: p1), fallback: "%@ SSH login")
        }
        /// %@ template
        internal static func template(_ p1: Any) -> String {
          return L10n.tr("Localizable", "settings.capacity.pools.template", String(describing: p1), fallback: "%@ template")
        }
        /// Pools
        internal static let title = L10n.tr("Localizable", "settings.capacity.pools.title", fallback: "Pools")
      }
      internal enum Pressure {
        /// critical
        internal static let critical = L10n.tr("Localizable", "settings.capacity.pressure.critical", fallback: "critical")
        /// normal
        internal static let normal = L10n.tr("Localizable", "settings.capacity.pressure.normal", fallback: "normal")
        /// warning
        internal static let warning = L10n.tr("Localizable", "settings.capacity.pressure.warning", fallback: "warning")
      }
      internal enum Resource {
        /// CPU cores
        internal static let cpu = L10n.tr("Localizable", "settings.capacity.resource.cpu", fallback: "CPU cores")
        /// macOS guests
        internal static let macos = L10n.tr("Localizable", "settings.capacity.resource.macos", fallback: "macOS guests")
        /// Memory
        internal static let memory = L10n.tr("Localizable", "settings.capacity.resource.memory", fallback: "Memory")
      }
      internal enum Role {
        /// Tart cache
        internal static let cache = L10n.tr("Localizable", "settings.capacity.role.cache", fallback: "Tart cache")
        /// startup drive
        internal static let startup = L10n.tr("Localizable", "settings.capacity.role.startup", fallback: "startup drive")
        /// VM library
        internal static let virtualMachines = L10n.tr("Localizable", "settings.capacity.role.virtual_machines", fallback: "VM library")
      }
      internal enum Shortfall {
        /// Needs %d CPU cores; the host has %d.
        internal static func cpu(_ p1: Int, _ p2: Int) -> String {
          return L10n.tr("Localizable", "settings.capacity.shortfall.cpu", p1, p2, fallback: "Needs %d CPU cores; the host has %d.")
        }
        /// macOS allows %d guests per host; this mix needs %d.
        internal static func macos(_ p1: Int, _ p2: Int) -> String {
          return L10n.tr("Localizable", "settings.capacity.shortfall.macos", p1, p2, fallback: "macOS allows %d guests per host; this mix needs %d.")
        }
        /// Needs %@ of memory; the host has %@.
        internal static func memory(_ p1: Any, _ p2: Any) -> String {
          return L10n.tr("Localizable", "settings.capacity.shortfall.memory", String(describing: p1), String(describing: p2), fallback: "Needs %@ of memory; the host has %@.")
        }
        /// The %@ needs %@; %@ free, %@ short.
        internal static func storage(_ p1: Any, _ p2: Any, _ p3: Any, _ p4: Any) -> String {
          return L10n.tr("Localizable", "settings.capacity.shortfall.storage", String(describing: p1), String(describing: p2), String(describing: p3), String(describing: p4), fallback: "The %@ needs %@; %@ free, %@ short.")
        }
      }
      internal enum Storage {
        /// Shared Tart cache
        internal static let cache = L10n.tr("Localizable", "settings.capacity.storage.cache", fallback: "Shared Tart cache")
        /// Growth per guest is a conservative budget, not measured on this host. Installed images and swap already reduced free space.
        internal static let footer = L10n.tr("Localizable", "settings.capacity.storage.footer", fallback: "Growth per guest is a conservative budget, not measured on this host. Installed images and swap already reduced free space.")
        /// Free Space
        internal static let free = L10n.tr("Localizable", "settings.capacity.storage.free", fallback: "Free Space")
        /// Held free for cleanup
        internal static let heldFree = L10n.tr("Localizable", "settings.capacity.storage.held_free", fallback: "Held free for cleanup")
        /// Storage can't be estimated. %@
        internal static func missing(_ p1: Any) -> String {
          return L10n.tr("Localizable", "settings.capacity.storage.missing", String(describing: p1), fallback: "Storage can't be estimated. %@")
        }
        /// %@ needed · %@ free
        internal static func needValue(_ p1: Any, _ p2: Any) -> String {
          return L10n.tr("Localizable", "settings.capacity.storage.need_value", String(describing: p1), String(describing: p2), fallback: "%@ needed · %@ free")
        }
        /// %d × %@
        internal static func perGuest(_ p1: Int, _ p2: Any) -> String {
          return L10n.tr("Localizable", "settings.capacity.storage.per_guest", p1, String(describing: p2), fallback: "%d × %@")
        }
        /// %@ guests
        internal static func pool(_ p1: Any) -> String {
          return L10n.tr("Localizable", "settings.capacity.storage.pool", String(describing: p1), fallback: "%@ guests")
        }
        /// The VM library and the startup drive are on different drives; each needs its own free space.
        internal static let separate = L10n.tr("Localizable", "settings.capacity.storage.separate", fallback: "The VM library and the startup drive are on different drives; each needs its own free space.")
        /// The VM library and the startup drive are on the same drive, so %@ + %@ = %@ must fit in its free space.
        internal static func shared(_ p1: Any, _ p2: Any, _ p3: Any) -> String {
          return L10n.tr("Localizable", "settings.capacity.storage.shared", String(describing: p1), String(describing: p2), String(describing: p3), fallback: "The VM library and the startup drive are on the same drive, so %@ + %@ = %@ must fit in its free space.")
        }
        /// %@ short
        internal static func short(_ p1: Any) -> String {
          return L10n.tr("Localizable", "settings.capacity.storage.short", String(describing: p1), fallback: "%@ short")
        }
        /// System headroom
        internal static let startupHeadroom = L10n.tr("Localizable", "settings.capacity.storage.startup_headroom", fallback: "System headroom")
        /// Startup Drive Needs
        internal static let startupNeeds = L10n.tr("Localizable", "settings.capacity.storage.startup_needs", fallback: "Startup Drive Needs")
        /// Startup drive total
        internal static let startupTotal = L10n.tr("Localizable", "settings.capacity.storage.startup_total", fallback: "Startup drive total")
        /// Further swap growth
        internal static let swap = L10n.tr("Localizable", "settings.capacity.storage.swap", fallback: "Further swap growth")
        /// Running guests still charged their whole budget: %d. Their growth so far isn't measured.
        internal static func unmeasured(_ p1: Int) -> String {
          return L10n.tr("Localizable", "settings.capacity.storage.unmeasured", p1, fallback: "Running guests still charged their whole budget: %d. Their growth so far isn't measured.")
        }
        /// VM Library Needs
        internal static let vmNeeds = L10n.tr("Localizable", "settings.capacity.storage.vm_needs", fallback: "VM Library Needs")
        /// VM library total
        internal static let vmTotal = L10n.tr("Localizable", "settings.capacity.storage.vm_total", fallback: "VM library total")
      }
      internal enum Tab {
        /// History
        internal static let history = L10n.tr("Localizable", "settings.capacity.tab.history", fallback: "History")
        /// Memory & Swap
        internal static let memory = L10n.tr("Localizable", "settings.capacity.tab.memory", fallback: "Memory & Swap")
        /// Overview
        internal static let overview = L10n.tr("Localizable", "settings.capacity.tab.overview", fallback: "Overview")
        /// VM Storage
        internal static let storage = L10n.tr("Localizable", "settings.capacity.tab.storage", fallback: "VM Storage")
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
      /// Disable default labels
      internal static let disableDefaultLabels = L10n.tr("Localizable", "settings.github_runner.disableDefaultLabels", fallback: "Disable default labels")
      /// Disable runner auto-update
      internal static let disableUpdates = L10n.tr("Localizable", "settings.github_runner.disableUpdates", fallback: "Disable runner auto-update")
      /// Group
      internal static let group = L10n.tr("Localizable", "settings.github_runner.group", fallback: "Group")
      /// Labels
      internal static let labels = L10n.tr("Localizable", "settings.github_runner.labels", fallback: "Labels")
      /// Name
      internal static let name = L10n.tr("Localizable", "settings.github_runner.name", fallback: "Name")
      /// Pool
      internal static let pool = L10n.tr("Localizable", "settings.github_runner.pool", fallback: "Pool")
      /// Runner jobs are served by another tool
      internal static let servedElsewhere = L10n.tr("Localizable", "settings.github_runner.servedElsewhere", fallback: "Runner jobs are served by another tool")
      internal enum DisableUpdates {
        /// This is meant to be used when a fixed version is pre-installed, otherwise Tartelet will install the latest version when the VM starts.
        internal static let subtitle = L10n.tr("Localizable", "settings.github_runner.disableUpdates.subtitle", fallback: "This is meant to be used when a fixed version is pre-installed, otherwise Tartelet will install the latest version when the VM starts.")
      }
      internal enum Group {
        /// acme
        internal static let prompt = L10n.tr("Localizable", "settings.github_runner.group.prompt", fallback: "acme")
      }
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
      internal enum ServedElsewhere {
        /// Tartelet stops asking for a GitHub App and keeps its own runner pools stopped on this Mac.
        internal static let subtitle = L10n.tr("Localizable", "settings.github_runner.servedElsewhere.subtitle", fallback: "Tartelet stops asking for a GitHub App and keeps its own runner pools stopped on this Mac.")
      }
    }
    internal enum Manual {
      /// Add VM…
      internal static let add = L10n.tr("Localizable", "settings.manual.add", fallback: "Add VM…")
      /// No manual VMs. Running VMs in other Tart libraries appear here.
      internal static let empty = L10n.tr("Localizable", "settings.manual.empty", fallback: "No manual VMs. Running VMs in other Tart libraries appear here.")
      /// External controller
      internal static let external = L10n.tr("Localizable", "settings.manual.external", fallback: "External controller")
      /// Persistent VMs never run jobs and are never recycled. Removing one from this list keeps the VM and its disk.
      internal static let footer = L10n.tr("Localizable", "settings.manual.footer", fallback: "Persistent VMs never run jobs and are never recycled. Removing one from this list keeps the VM and its disk.")
      /// Launcher VM
      internal static let launcher = L10n.tr("Localizable", "settings.manual.launcher", fallback: "Launcher VM")
      /// More
      internal static let more = L10n.tr("Localizable", "settings.manual.more", fallback: "More")
      /// Show Window
      internal static let `open` = L10n.tr("Localizable", "settings.manual.open", fallback: "Show Window")
      /// Brings this VM's existing window forward. It does not start, adopt or change the VM.
      internal static let openHelp = L10n.tr("Localizable", "settings.manual.open_help", fallback: "Brings this VM's existing window forward. It does not start, adopt or change the VM.")
      /// Outside Tart · read-only
      internal static let outsideTart = L10n.tr("Localizable", "settings.manual.outside_tart", fallback: "Outside Tart · read-only")
      /// Persistent copy
      internal static let persistent = L10n.tr("Localizable", "settings.manual.persistent", fallback: "Persistent copy")
      /// Remove from List
      internal static let remove = L10n.tr("Localizable", "settings.manual.remove", fallback: "Remove from List")
      /// Shut Down
      internal static let shutDown = L10n.tr("Localizable", "settings.manual.shut_down", fallback: "Shut Down")
      /// Start
      internal static let start = L10n.tr("Localizable", "settings.manual.start", fallback: "Start")
      /// Starts this VM after a capacity check. External VMs are only started by their own controller.
      internal static let startHelp = L10n.tr("Localizable", "settings.manual.start_help", fallback: "Starts this VM after a capacity check. External VMs are only started by their own controller.")
      /// %@ is still running. The shutdown request was delivered; nothing was forced.
      internal static func stillRunning(_ p1: Any) -> String {
        return L10n.tr("Localizable", "settings.manual.still_running", String(describing: p1), fallback: "%@ is still running. The shutdown request was delivered; nothing was forced.")
      }
      /// Manual VMs
      internal static let title = L10n.tr("Localizable", "settings.manual.title", fallback: "Manual VMs")
      internal enum Sheet {
        /// Add
        internal static let add = L10n.tr("Localizable", "settings.manual.sheet.add", fallback: "Add")
        /// Cancel
        internal static let cancel = L10n.tr("Localizable", "settings.manual.sheet.cancel", fallback: "Cancel")
        /// Choose…
        internal static let choose = L10n.tr("Localizable", "settings.manual.sheet.choose", fallback: "Choose…")
        /// Persistent copy
        internal static let copy = L10n.tr("Localizable", "settings.manual.sheet.copy", fallback: "Persistent copy")
        /// Creates one stopped copy in the selected library. The template is not changed. No GitHub setup, runner, labels or hooks.
        internal static let copyFooter = L10n.tr("Localizable", "settings.manual.sheet.copy_footer", fallback: "Creates one stopped copy in the selected library. The template is not changed. No GitHub setup, runner, labels or hooks.")
        /// Create Copy
        internal static let create = L10n.tr("Localizable", "settings.manual.sheet.create", fallback: "Create Copy")
        /// Run by another tool
        internal static let launcher = L10n.tr("Localizable", "settings.manual.sheet.launcher", fallback: "Run by another tool")
        /// CPUs
        internal static let launcherCpus = L10n.tr("Localizable", "settings.manual.sheet.launcher_cpus", fallback: "CPUs")
        /// Tartelet runs these commands as you, in a shell. The status command prints running or stopped as its first word. Start checks that the host has room for the CPUs and memory above first. A guest name, such as the QEMU -name of its process, shows the running guest on this VM's row instead of listing it again as outside Tart. So does a status line such as running (pid 4242), for the one guest started under that process. Shut Down runs the stop command and never ends the VM itself.
        internal static let launcherFooter = L10n.tr("Localizable", "settings.manual.sheet.launcher_footer", fallback: "Tartelet runs these commands as you, in a shell. The status command prints running or stopped as its first word. Start checks that the host has room for the CPUs and memory above first. A guest name, such as the QEMU -name of its process, shows the running guest on this VM's row instead of listing it again as outside Tart. So does a status line such as running (pid 4242), for the one guest started under that process. Shut Down runs the stop command and never ends the VM itself.")
        /// Guest name (optional)
        internal static let launcherGuestName = L10n.tr("Localizable", "settings.manual.sheet.launcher_guest_name", fallback: "Guest name (optional)")
        /// Memory (GiB)
        internal static let launcherMemory = L10n.tr("Localizable", "settings.manual.sheet.launcher_memory", fallback: "Memory (GiB)")
        /// Start command
        internal static let launcherStart = L10n.tr("Localizable", "settings.manual.sheet.launcher_start", fallback: "Start command")
        /// Status command
        internal static let launcherStatus = L10n.tr("Localizable", "settings.manual.sheet.launcher_status", fallback: "Status command")
        /// Stop command
        internal static let launcherStop = L10n.tr("Localizable", "settings.manual.sheet.launcher_stop", fallback: "Stop command")
        /// Tart library
        internal static let library = L10n.tr("Localizable", "settings.manual.sheet.library", fallback: "Tart library")
        /// VM
        internal static let machine = L10n.tr("Localizable", "settings.manual.sheet.machine", fallback: "VM")
        /// Source
        internal static let method = L10n.tr("Localizable", "settings.manual.sheet.method", fallback: "Source")
        /// Name
        internal static let name = L10n.tr("Localizable", "settings.manual.sheet.name", fallback: "Name")
        /// No VMs in this library
        internal static let noMachines = L10n.tr("Localizable", "settings.manual.sheet.no_machines", fallback: "No VMs in this library")
        /// Purpose
        internal static let purpose = L10n.tr("Localizable", "settings.manual.sheet.purpose", fallback: "Purpose")
        /// Manual VM
        internal static let purposeManual = L10n.tr("Localizable", "settings.manual.sheet.purpose_manual", fallback: "Manual VM")
        /// GitHub runner
        internal static let purposeRunner = L10n.tr("Localizable", "settings.manual.sheet.purpose_runner", fallback: "GitHub runner")
        /// Existing VM
        internal static let reference = L10n.tr("Localizable", "settings.manual.sheet.reference", fallback: "Existing VM")
        /// Its own controller keeps starting and stopping it. Tartelet shows its state and opens its window.
        internal static let referenceFooter = L10n.tr("Localizable", "settings.manual.sheet.reference_footer", fallback: "Its own controller keeps starting and stopping it. Tartelet shows its state and opens its window.")
        /// Runner pools are set above under Pools and need a GitHub connection. A manual VM needs neither.
        internal static let runnerHint = L10n.tr("Localizable", "settings.manual.sheet.runner_hint", fallback: "Runner pools are set above under Pools and need a GitHub connection. A manual VM needs neither.")
        /// Template
        internal static let template = L10n.tr("Localizable", "settings.manual.sheet.template", fallback: "Template")
        /// Add VM
        internal static let title = L10n.tr("Localizable", "settings.manual.sheet.title", fallback: "Add VM")
      }
      internal enum State {
        /// Library offline
        internal static let libraryUnavailable = L10n.tr("Localizable", "settings.manual.state.library_unavailable", fallback: "Library offline")
        /// Missing
        internal static let missing = L10n.tr("Localizable", "settings.manual.state.missing", fallback: "Missing")
        /// Running
        internal static let running = L10n.tr("Localizable", "settings.manual.state.running", fallback: "Running")
        /// Starting
        internal static let starting = L10n.tr("Localizable", "settings.manual.state.starting", fallback: "Starting")
        /// Stopped
        internal static let stopped = L10n.tr("Localizable", "settings.manual.state.stopped", fallback: "Stopped")
        /// Shutting down
        internal static let stopping = L10n.tr("Localizable", "settings.manual.state.stopping", fallback: "Shutting down")
        /// Suspended
        internal static let suspended = L10n.tr("Localizable", "settings.manual.state.suspended", fallback: "Suspended")
        /// Unknown
        internal static let unknown = L10n.tr("Localizable", "settings.manual.state.unknown", fallback: "Unknown")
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
      /// Keep this Mac Awake While Runners or Role VMs Run
      internal static let keepAwake = L10n.tr("Localizable", "settings.virtual_machine.keep_awake", fallback: "Keep this Mac Awake While Runners or Role VMs Run")
      /// Prevents idle sleep while a runner pool or a slots role VM is running. The hold is released when they stop, and when Tartelet quits.
      internal static let keepAwakeFooter = L10n.tr("Localizable", "settings.virtual_machine.keep_awake_footer", fallback: "Prevents idle sleep while a runner pool or a slots role VM is running. The hold is released when they stop, and when Tartelet quits.")
      /// Launch the Headless Daemon at Login
      internal static let launchAtLogin = L10n.tr("Localizable", "settings.virtual_machine.launch_at_login", fallback: "Launch the Headless Daemon at Login")
      /// After login the daemon restores runner pools and the slots plan without opening the menu bar.
      internal static let launchAtLoginFooter = L10n.tr("Localizable", "settings.virtual_machine.launch_at_login_footer", fallback: "After login the daemon restores runner pools and the slots plan without opening the menu bar.")
      /// Can’t read the Tart library.
      internal static let libraryUnavailable = L10n.tr("Localizable", "settings.virtual_machine.library_unavailable", fallback: "Can’t read the Tart library.")
      /// No %@ templates available
      internal static func noVirtualMachinesAvailable(_ p1: Any) -> String {
        return L10n.tr("Localizable", "settings.virtual_machine.no_virtual_machines_available", String(describing: p1), fallback: "No %@ templates available")
      }
      /// SSH
      internal static let ssh = L10n.tr("Localizable", "settings.virtual_machine.ssh", fallback: "SSH")
      /// Manual VMs are never started automatically.
      internal static let startOnLaunchFooter = L10n.tr("Localizable", "settings.virtual_machine.start_on_launch_footer", fallback: "Manual VMs are never started automatically.")
      /// Start Runner Pools on App Launch
      internal static let startVirtualMachinesOnAppLaunch = L10n.tr("Localizable", "settings.virtual_machine.start_virtual_machines_on_app_launch", fallback: "Start Runner Pools on App Launch")
      /// Tart Home
      internal static let tartHome = L10n.tr("Localizable", "settings.virtual_machine.tart_home", fallback: "Tart Home")
      /// Doesn’t match the %@ pool.
      internal static func templateMismatch(_ p1: Any) -> String {
        return L10n.tr("Localizable", "settings.virtual_machine.template_mismatch", String(describing: p1), fallback: "Doesn’t match the %@ pool.")
      }
      /// Unknown
      internal static let unknown = L10n.tr("Localizable", "settings.virtual_machine.unknown", fallback: "Unknown")
      /// 1 VM hidden (unreadable OS).
      internal static let unreadableSystem = L10n.tr("Localizable", "settings.virtual_machine.unreadable_system", fallback: "1 VM hidden (unreadable OS).")
      /// %d VMs hidden (unreadable OS).
      internal static func unreadableSystems(_ p1: Int) -> String {
        return L10n.tr("Localizable", "settings.virtual_machine.unreadable_systems", p1, fallback: "%d VMs hidden (unreadable OS).")
      }
      internal enum Count {
        /// Each pool starts with its saved number of machines the next time it starts. A start the host cannot fit waits until it can; the saved number never changes on its own.
        internal static let footer = L10n.tr("Localizable", "settings.virtual_machine.count.footer", fallback: "Each pool starts with its saved number of machines the next time it starts. A start the host cannot fit waits until it can; the saved number never changes on its own.")
        /// One
        internal static let one = L10n.tr("Localizable", "settings.virtual_machine.count.one", fallback: "One")
        /// Two
        internal static let two = L10n.tr("Localizable", "settings.virtual_machine.count.two", fallback: "Two")
        /// None
        internal static let zero = L10n.tr("Localizable", "settings.virtual_machine.count.zero", fallback: "None")
      }
      internal enum Cpu {
        /// How many virtual CPUs a start may promise per physical core, counting every running VM. None keeps each VM on its own core.
        internal static let footer = L10n.tr("Localizable", "settings.virtual_machine.cpu.footer", fallback: "How many virtual CPUs a start may promise per physical core, counting every running VM. None keeps each VM on its own core.")
        /// Up to 4×
        internal static let four = L10n.tr("Localizable", "settings.virtual_machine.cpu.four", fallback: "Up to 4×")
        /// None (1×)
        internal static let `none` = L10n.tr("Localizable", "settings.virtual_machine.cpu.none", fallback: "None (1×)")
        /// Up to 3×
        internal static let thrice = L10n.tr("Localizable", "settings.virtual_machine.cpu.thrice", fallback: "Up to 3×")
        /// CPU Oversubscription
        internal static let title = L10n.tr("Localizable", "settings.virtual_machine.cpu.title", fallback: "CPU Oversubscription")
        /// Up to 2×
        internal static let twice = L10n.tr("Localizable", "settings.virtual_machine.cpu.twice", fallback: "Up to 2×")
      }
      internal enum Pressure {
        /// Critical memory pressure always holds a start. At warning, running VMs still count against the host's memory and CPUs.
        internal static let footer = L10n.tr("Localizable", "settings.virtual_machine.pressure.footer", fallback: "Critical memory pressure always holds a start. At warning, running VMs still count against the host's memory and CPUs.")
        /// Normal only
        internal static let normal = L10n.tr("Localizable", "settings.virtual_machine.pressure.normal", fallback: "Normal only")
        /// Start VMs at Memory Pressure
        internal static let title = L10n.tr("Localizable", "settings.virtual_machine.pressure.title", fallback: "Start VMs at Memory Pressure")
        /// Normal or warning
        internal static let warning = L10n.tr("Localizable", "settings.virtual_machine.pressure.warning", fallback: "Normal or warning")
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
