@smoke @workspace
Feature: Switching Between Personal and Organization Workspaces
  As a developer working across personal repos and organizations
  I want to switch workspaces from the header selector cleanly
  So that each workspace stays strictly scoped and remembers my selection

  Background:
    Given the current time is "2026-12-06T12:00:00Z"
    And I am signed in as "abraham"

  Scenario: Switching to an organization scopes tasks strictly to that organization and persists preference
    Given "Personal" contains an open assigned issue #12 "Personal task"
    And organization "acme-org" contains an open assigned issue #884 "Org payments bug"
    When I switch to workspace "acme-org"
    Then the active workspace should be "acme-org"
    And the focused task should be issue #884
    And the queue should not contain issue #12
    And the saved last workspace preference should be "acme-org"

  Scenario: Personal mode includes open unassigned issues and PRs opened on repositories in the personal namespace
    Given "Personal" contains an open repository issue #301 "Contributor bug report" opened by "sara"
    And "Personal" contains an open repository PR #302 "Contributor bug fix" opened by "sara"
    When I load the "Personal" workspace
    Then the focused task should be PR #302
    And the ranking reasons should include "Open PR"
    And the next queued task should be issue #301
