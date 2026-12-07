@smoke @async @resilience
Feature: First-Class Async States and Partial-Failure Resilience
  As a developer using Right Meow across spotty networks and org rate limits
  I want cached content to render immediately and partial errors to degrade gracefully
  So that one failing endpoint never blanks out my focus queue

  Background:
    Given the current time is "2026-12-06T12:00:00Z"
    And I am signed in as "abraham"

  Scenario: Cached workspace renders immediately while refreshing in background
    Given "acme-org" has cached issue #884 in local storage
    And the GitHub API is held in flight for "acme-org"
    And organization "acme-org" contains an authored PR #892 "New urgent fix" with a merge conflict
    When I begin switching to workspace "acme-org"
    Then the load state should be refreshing with focused task issue #884
    When the GitHub API finishes responding
    Then the load state should be "success" with refreshing disabled
    And the focused task should be PR #892

  Scenario: Rate-limited notifications degrade gracefully without blocking healthy sources
    Given organization "acme-org" contains a direct review request PR #700 "Clean PR"
    And the GitHub notifications endpoint returns HTTP 403 rate limited
    When I switch to workspace "acme-org"
    Then the load state should be "success" with partial warnings
    And the focused task should be PR #700
    And the partial warnings should mention "Notifications rate-limited"

  Scenario: Cold fatal SAML SSO error renders failure with SSO authorization retry
    Given all GitHub endpoints require SAML SSO for "corp" at "https://github.com/orgs/corp/sso"
    When I switch to workspace "corp"
    Then the load state should be "failure" with SSO retry URL "https://github.com/orgs/corp/sso"

  Scenario: Snoozed task hides until its local timer expires then resurfaces
    Given "Personal" contains an open assigned issue #101 "Follow up later"
    When I load the "Personal" workspace
    And I snooze issue #101 for 60 minutes
    Then the load state should be "success" with an empty queue
    When 61 minutes elapse
    And I refresh the current workspace
    Then the focused task should be issue #101
