@smoke @prioritization
Feature: Prioritizing and Deduplicating GitHub Tasks
  As a developer triaging GitHub work
  I want the single highest-leverage task surfaced with explainable reasons
  So that I can act immediately without scanning notifications

  Background:
    Given the current time is "2026-12-06T12:00:00Z"
    And I am signed in as "abraham"

  Scenario: Copilot waiting for user outranks PR merge conflict and assigned issue
    Given "Personal" contains an open assigned issue #101 "Update README"
    And "Personal" contains an authored PR #418 "Fix org switch race" with a merge conflict
    And "Personal" contains a Copilot cloud agent session "task-420" in state "waiting_for_user" linked to PR #420
    When I load the "Personal" workspace
    Then the load state should be "success"
    And the focused task should be PR #420
    And the ranking reasons should include "Copilot waiting for you"
    And the next queued task should be PR #418

  Scenario: Deduplicating a PR across multiple GitHub sources preserves all signals
    Given "Personal" contains an authored PR #418 "Fix org switch race" with 2 failing CI checks
    And "Personal" has an unread mention notification "thread-418" for PR #418
    When I load the "Personal" workspace
    Then the queue should contain 1 task for PR #418
    And the focused task sources should include "authoredPR", "directMention", and "unreadNotification"

  Scenario: Personal workspace strictly excludes organization repositories
    Given "Personal" contains an open assigned issue #12 "Polish animations"
    And organization "acme-org" contains an authored PR #99 "Broken API" with 2 failing CI checks
    When I load the "Personal" workspace
    Then the focused task should be issue #12
    And the queue should not contain PR #99

  Scenario: Switching ranking preset to unblockTeam promotes direct review requests
    Given "Personal" contains an authored PR #201 "Needs fixes" with changes requested
    And "Personal" contains a direct review request PR #202 "Teammate feature"
    When I load the "Personal" workspace
    Then the focused task should be PR #201
    When I switch the ranking preset to "unblockTeam"
    Then the focused task should be PR #202

  Scenario: Sub-issues of an assigned epic outrank regular assigned issues
    Given "Personal" contains an open assigned issue #101 "Unrelated cleanup"
    And "Personal" contains an open assigned epic issue #200 "Q4 Architecture" with label "epic"
    And "Personal" contains an open assigned sub-issue #201 "Migrate schema" under issue #200
    When I load the "Personal" workspace
    Then the focused task should be issue #201
    And the ranking reasons should include "Epic sub-issue"
