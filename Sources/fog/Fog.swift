import ArgumentParser
import FogMachine
import Foundation

@main
struct Fog: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "fog",
        abstract: "Share heavy work between nearby devices.",
        discussion: """
            Set the FOG_GROUP environment variable to a group code to work together with other devices. Without it, \
            everything runs on this Mac alone.

              export FOG_GROUP=$(fog group new)
              fog worker                         # on every Mac that should help
              fog plan --center 39.9,-105.3      # on the Mac that needs the result
            """,
        version: "5.0.0",
        subcommands: [
            GroupCommand.self, WorkerCommand.self, PlanCommand.self, SearchAreaCommand.self, ScanCommand.self,
            TilesCommand.self, BenchCommand.self,
        ]
    )
}

struct GroupCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "group",
        abstract: "Manage group codes.",
        subcommands: [New.self]
    )

    struct New: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Print a new random group code.",
            discussion: "Anyone with the code can join the group, so treat it like a password."
        )

        func run() { print(GroupCode().text) }
    }
}
