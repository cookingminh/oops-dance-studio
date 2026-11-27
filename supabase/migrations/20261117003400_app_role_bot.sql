-- The AI assistant's own account (api-contract §2): a fifth role, 'bot', for the one profile the support chat's
-- assistant signs in as (private.ai_config, migration 20261117003500_support_assistant.sql).
--   * Set up by hand in the SQL editor (private.ai_set_bot), never from the app: an admin can neither give the role
--     nor take it away, and the admin-users function only creates the other four.
--   * It has fewer rights than a guest: every RPC checks the role and none lets 'bot' in, except the assistant's reply.
--   * No page of its own: signing in to the website with it leads to the home page.
-- Its own migration: a new enum value can't be used in the transaction that adds it.
alter type public.app_role add value if not exists 'bot';
