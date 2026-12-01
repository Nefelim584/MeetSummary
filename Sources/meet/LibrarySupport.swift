import Foundation
import MeetingCore

func openMeetingLibrary(config: AppConfig) throws -> MeetingLibrary {
    let library = try MeetingLibrary(paths: config.paths)
    try library.syncFromDisk(recordingsDirectory: config.paths.recordings)
    return library
}

func refreshLibraryAndNotes(
    meeting: MeetingMetadata,
    paths: Paths
) throws {
    let library = try MeetingLibrary(paths: paths)
    try library.refresh(meeting: meeting)
    try MeetingExportService.refreshExisting(
        meeting: meeting,
        library: library
    )
}
