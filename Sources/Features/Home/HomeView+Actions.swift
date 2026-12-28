import CoreStorage
import Foundation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

extension HomeView {
    func openAppSettings() {
        #if canImport(UIKit)
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
        #endif
    }

    func togglePin(_ note: Note) async {
        var copy = note
        copy.isPinned.toggle()
        copy.updatedAt = Date()
        try? await mainDB.saveNote(copy)
        await reloadData()
        onDataChanged()
    }

    func toggleArchive(_ note: Note) async {
        var copy = note
        copy.isArchived.toggle()
        copy.updatedAt = Date()
        try? await mainDB.saveNote(copy)
        await reloadData()
        onDataChanged()
    }

    func trashNote(_ id: UUID) async {
        try? await mainDB.moveToTrash(noteID: id)
        await reloadData()
        onDataChanged()
    }

    func restoreTrashed(_ id: UUID) async {
        try? await mainDB.restoreFromTrash(noteID: id)
        await reloadData()
        onDataChanged()
    }

    func shredTrashed(_ id: UUID) async {
        try? await mainDB.permanentlyDeleteNote(id: id)
        await reloadData()
        onDataChanged()
    }

    func addTask(_ title: String, recurrence: TaskRecurrence) {
        Task {
            do {
                try await mainDB.saveTask(QuickTask(title: title, recurrence: recurrence))
                await reloadData()
                onDataChanged()
            } catch { errorMessage = "Could not save task." }
        }
    }

    func toggleTask(_ task: QuickTask) {
        Task {
            var updated = task
            updated.isCompleted.toggle()
            do {
                try await mainDB.saveTask(updated)
                await reloadData()
                onDataChanged()
            } catch { errorMessage = "Could not update task." }
        }
    }

    func deleteTasks(_ offsets: IndexSet) {
        let toDelete = offsets.map { tasks[$0].id }
        Task {
            for id in toDelete { try? await mainDB.deleteTask(id: id) }
            await reloadData()
            onDataChanged()
        }
    }

    public func reloadData() async {
        do {
            _ = try? await mainDB.purgeExpiredSelfDestructNotes(now: Date())
            _ = try? await mainDB.purgeExpiredTrash(olderThanDays: 30, now: Date())
            let all = try await mainDB.fetchNotes(includeTrashed: true)
            notes = all.filter { $0.deletedAt == nil }
            trashedNotes = all.filter { $0.deletedAt != nil }
            customFolders = try await mainDB.fetchFolders()
            tasks = try await mainDB.fetchTasks()
            await runSearch()
            errorMessage = nil
        } catch { errorMessage = "Failed to load stored notes." }
    }

    func runSearch() async {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            searchHits = []
            return
        }
        do {
            searchHits = try await searchService.search(query: trimmed)
            errorMessage = nil
        } catch {
            searchHits = []
            errorMessage = "Search failed. Please try again."
        }
    }
}
