@smoke @actions
Feature: Performing In-App GitHub Actions
  As a developer triaging tasks in Right Meow
  I want to act on issues, PRs, and notifications inside the app
  So that my queue updates immediately and failures never lose my drafts

  Background:
    Given the current time is "2026-12-06T12:00:00Z"
    And I am signed in as "abraham"

  Scenario: Failed PR review preserves user draft text for retry
    Given organization "acme-org" contains a direct review request PR #418 "Fix org race"
    And submitting a PR review for PR #418 returns HTTP 422 "Pull request is already closed"
    When I switch to workspace "acme-org"
    And I submit a "REQUEST_CHANGES" review on PR #418 with body "Please cancel the prior Task"
    Then the action state should be "failed" preserving draft "Please cancel the prior Task"

  Scenario: Closing an issue advances the queue and Undo Reopen restores it
    Given "Personal" contains an open assigned issue #101 "Old bug"
    When I load the "Personal" workspace
    And I close issue #101 as "completed"
    Then GitHub received PATCH "/repos/abraham/right-meow/issues/101"
    And the load state should be "success" with an empty queue
    When I undo closing issue #101
    Then the focused task should be issue #101

  Scenario: Marking a notification-only task read removes it from the queue
    Given "Personal" has a standalone unread notification "thread-90" titled "Release discussion"
    When I load the "Personal" workspace
    And I mark the focused notification read
    Then GitHub received PATCH "/notifications/threads/thread-90"
    And the load state should be "success" with an empty queue

  Scenario: Skipping the focused task advances immediately without hitting GitHub
    Given "Personal" contains an authored PR #418 "Conflict PR" with a merge conflict
    And "Personal" contains an open assigned issue #101 "Next issue"
    When I load the "Personal" workspace
    And I skip the focused task
    Then the focused task should be issue #101
