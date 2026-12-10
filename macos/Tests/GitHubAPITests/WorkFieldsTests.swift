import GitHubAPI
import Testing

@Suite("Work field profiles & generated GraphQL documents")
struct WorkFieldsTests {
    @Test(
        "Each work search selects only the fields its slice's signals read",
        arguments: [
            (
                WorkSearchSlice.authoredPR,
                ["reviewThreads", "mergeable", "reviewDecision", "checkRunCountsByState", "checkSuites"],
                ["reviewRequests", "... on Issue"]
            ),
            (
                WorkSearchSlice.reviewRequested,
                ["reviewRequests", "checkRunCountsByState", "additions deletions", "viewerPermission"],
                ["reviewThreads", "mergeable", "reviewDecision", "... on Issue"]
            ),
            (
                WorkSearchSlice.assignedIssue,
                ["issueType", "issueDependenciesSummary", "parent {"],
                ["... on PullRequest"]
            ),
            (
                WorkSearchSlice.mention,
                ["... on PullRequest", "... on Issue", "checkSuites", "parent {"],
                ["reviewThreads", "reviewRequests", "checkRunCountsByState", "issueType"]
            ),
            (
                WorkSearchSlice.ownedRepo,
                ["reviewThreads", "mergeable", "reviewDecision", "parent {", "issueDependenciesSummary"],
                ["reviewRequests", "issueType"]
            ),
        ]
    )
    func searchDocumentsSelectPerSliceFields(slice: WorkSearchSlice, included: [String], excluded: [String]) {
        let document = GitHubGraphQLQueries.workSearchPage(slice: slice, includeProjectStatus: true)

        for field in included {
            #expect(document.contains(field), "\(slice) should select \(field)")
        }
        for field in excluded + ["mergeStateStatus", "contexts(first: 50)"] {
            #expect(!document.contains(field), "\(slice) should not select \(field)")
        }
    }

    @Test("Projects (v2) Status is requested only when the token can read projects")
    func projectStatusRequiresScope() {
        for slice in WorkSearchSlice.allCases {
            #expect(
                GitHubGraphQLQueries.workSearchPage(slice: slice, includeProjectStatus: true).contains("projectItems"))
            #expect(
                !GitHubGraphQLQueries.workSearchPage(slice: slice, includeProjectStatus: false).contains("projectItems")
            )
        }
        #expect(
            !GitHubGraphQLQueries.singlePullRequest(number: 1, includeProjectStatus: false).contains("projectItems"))
    }

    @Test("Every work field is fetched by some generated document for each node kind it applies to")
    func everyWorkFieldIsFetched() {
        let profiles =
            WorkSearchSlice.allCases.map { WorkFieldProfile.search($0, includeProjectStatus: true) }
            + [.singlePullRequest(includeProjectStatus: true), .mergeStates]

        for field in WorkField.allCases {
            for kind in field.kinds {
                #expect(
                    profiles.contains { $0.fields(for: kind).contains(field) },
                    "\(field) on \(kind) is never fetched"
                )
            }
        }
    }
}
