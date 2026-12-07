@smoke @activity
Feature: Activity Log Sidebar and Secret Redaction
  As a developer debugging API requests and actions
  I want a toggleable sidebar logging activity with strict token redaction
  So that I can inspect errors and latencies safely

  Background:
    Given the current time is "2026-12-06T12:00:00Z"
    And I am signed in as "abraham"

  Scenario: Toggling the Activity Log sidebar loads persisted entries and filters Errors cleanly
    Given organization "acme-org" contains an open assigned issue #884 "Healthy issue"
    And the GitHub notifications endpoint returns HTTP 403 rate limited
    When I switch to workspace "acme-org"
    And I record a traced API call "GET /agents/tasks" with status 200
    And I record a traced API call "GET /notifications" with status 403 error "Rate limited"
    And I toggle the Activity Log sidebar
    Then the Activity Log sidebar should be visible with at least 2 entries
    When I filter the Activity Log to "errors"
    Then all visible Activity Log entries should be warnings or errors

  Scenario: Copying the Activity Log redacts secrets and clearing empties the log
    Given I toggle the Activity Log sidebar
    And an activity entry is logged containing a synthetic secret token
    When I copy the Activity Log
    Then the clipboard should contain "[REDACTED]" and not the raw secret
    When I clear the Activity Log
    Then the Activity Log should have 0 entries
