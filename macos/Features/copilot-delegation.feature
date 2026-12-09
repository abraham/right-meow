@smoke @copilot @actions
Feature: Delegating Work to Copilot Cloud Agent
  As a developer offloading well-scoped tasks
  I want to assign issues or start standalone tasks with Copilot cloud agent
  So that Copilot can open draft PRs while I keep focusing

  Background:
    Given the current time is "2026-12-06T12:00:00Z"
    And I am signed in as "abraham"

  Scenario: Assigning an issue to Copilot cloud agent sends agent_assignment and patches local state
    Given organization "acme-org" contains an open assigned issue #884 "Add 0-byte webhook test"
    When I switch to workspace "acme-org"
    And I assign issue #884 to Copilot on branch "main" with instructions "Add 0-byte test"
    Then GitHub received POST "/repos/acme-org/api/issues/884/assignees" containing "copilot-swe-agent[bot]"
    And the action state should be "succeeded"

  Scenario: Starting a standalone Copilot cloud agent task posts prompt to the agent tasks endpoint
    Given I load the "Personal" workspace
    When I start a standalone Copilot task in "abraham/right-meow" on branch "main" with prompt "Add dark mode contrast check"
    Then GitHub received POST "/agents/repos/abraham/right-meow/tasks" containing "Add dark mode contrast check"
    And the action state should be "succeeded"
