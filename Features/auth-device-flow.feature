@smoke @auth
Feature: GitHub OAuth Device Flow and Account Isolation
  As a macOS developer
  I want to sign in securely with GitHub Device Flow and keep account data isolated
  So that tokens stay in Keychain and private org data never leaks across accounts

  Background:
    Given the current time is "2026-12-06T12:00:00Z"

  Scenario: Signing in via OAuth Device Flow handles pending and slow_down before completing
    Given GitHub Device Flow will return code "WDJB-MJHT" and authorize "abraham" after pending and slow_down
    And "abraham" belongs to organization "acme-org"
    When I start GitHub Device Flow sign-in
    Then the auth state should be signed in as "abraham"
    And the available workspaces should include "Personal (abraham)" and "acme-org"

  Scenario: Mid-session 401 requires re-authentication without deleting local snoozes
    Given I am signed in as "abraham"
    And "Personal" has a snoozed issue #101 "Keep me safe" for 2 hours
    When a mid-session 401 unauthorized error occurs
    Then the auth state should require re-authentication for "abraham"
    And "Personal" should still have 1 active snoozed task

  Scenario: Signing out clears the stored session and purges cached GitHub data
    Given I am signed in as "abraham"
    And "Personal" has cached issue #101 in local storage
    When I sign out
    Then the auth state should be signed out
    And local cache for "Personal" should be empty
