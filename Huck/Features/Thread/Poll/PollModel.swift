//
//  PollModel.swift
//  Huck
//
//  Created by James Asbury on 10/3/26.
//

import OSLog
import SwiftUI

/// A poll's options and the reader's votes in it, for the poll shown above a
/// thread.
///
/// The vote state lives here rather than in `InteractionStore`, which exists
/// to keep a story consistent across the many places it's shown. A poll's
/// options are only ever shown in one place, and the reader's votes are read
/// back from Hacker News each time the poll is opened, so there's nothing to
/// keep in step or to persist.
@MainActor
@Observable
final class PollModel {
    let pollID: Int
    let optionIDs: [Int]

    private(set) var options: [PollOption] = []

    /// Why the options couldn't be loaded, if they couldn't.
    private(set) var loadError: (any Error)?

    /// `nil` until read, and whenever the reader is signed out.
    private(set) var ballot: PollBallot?

    /// Optimistic change to each option's count while a vote is applied, so
    /// the bars move on the tap rather than on the next load.
    private var voteDeltas: [Int: Int] = [:]

    /// Options with a vote on its way, so a quick second tap can't race it.
    private var votesInFlight: Set<Int> = []

    init(pollID: Int, optionIDs: [Int]) {
        self.pollID = pollID
        self.optionIDs = optionIDs
    }

    // MARK: - Reading

    func votes(for option: PollOption) -> Int {
        option.votes + voteDeltas[option.id, default: 0]
    }

    var totalVotes: Int {
        options.reduce(0) { $0 + votes(for: $1) }
    }

    /// The option's fraction of all votes cast, from 0 to 1.
    func share(of option: PollOption) -> Double {
        let total = totalVotes
        return total > 0 ? Double(votes(for: option)) / Double(total) : 0
    }

    func isVoted(_ option: PollOption) -> Bool {
        ballot?.voted.contains(option.id) ?? false
    }

    /// Whether Hacker News has closed the poll. Known only once a signed-in
    /// reader's ballot has loaded; until then it's presumed open, and a tap
    /// finds out.
    var isClosed: Bool {
        ballot.map { !$0.isOpen } ?? false
    }

    // MARK: - Loading

    func loadOptions(using api: any HackerNewsService) async {
        guard options.isEmpty else { return }
        do {
            options = try await api.getPollOptions(ids: optionIDs)
            loadError = nil
        } catch {
            if !error.isCancellation { loadError = error }
        }
    }

    /// Reads the reader's votes, or clears them when no one is signed in. A
    /// ballot that can't be read is left as it was: the results still show,
    /// and a vote reads it again first.
    func loadBallot(using api: any HackerNewsService) async {
        let pollID = pollID
        do {
            ballot = try await api.pollBallot(pollID: pollID, optionIDs: optionIDs)
        } catch {
            Logger.interactions.notice("Couldn't read the ballot for poll \(pollID, privacy: .public): \(error, privacy: .public)")
        }
    }

    // MARK: - Voting

    /// Votes for an option, or withdraws the vote if it has one: updated
    /// optimistically, and rolled back — then rethrown, for the caller to
    /// report — if Hacker News refuses. Callers gate this behind login.
    func toggleVote(on option: PollOption, using api: any HackerNewsService) async throws {
        let id = option.id
        guard !votesInFlight.contains(id) else { return }
        votesInFlight.insert(id)
        defer { votesInFlight.remove(id) }

        // Tapped before the ballot arrived — straight after signing in, say.
        if ballot == nil {
            ballot = try await api.pollBallot(pollID: pollID, optionIDs: optionIDs)
        }
        // No ballot means no session; no token, an option HN won't take votes on.
        guard let ballot else { throw APIError.notLoggedIn }
        guard ballot.tokens[id] != nil else { throw APIError.voteUnavailable }

        let wasVoted = ballot.voted.contains(id)
        setVoted(!wasVoted, on: id)
        do {
            try await api.setPollVote(optionID: id, voted: !wasVoted, ballot: ballot)
        } catch {
            setVoted(wasVoted, on: id)
            Logger.interactions.error("Poll vote on option \(id, privacy: .public) failed, rolled back: \(error, privacy: .public)")
            throw error
        }
    }

    private func setVoted(_ voted: Bool, on id: Int) {
        guard ballot?.voted.contains(id) != voted else { return }
        if voted {
            ballot?.voted.insert(id)
        } else {
            ballot?.voted.remove(id)
        }
        voteDeltas[id, default: 0] += voted ? 1 : -1
    }
}
