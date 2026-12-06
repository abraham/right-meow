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
