-- PostgreSQL indexes primary keys and unique constraints, but not foreign keys. Every
-- "rows belonging to X" lookup below was a full table scan. Columns already covered by the
-- leading column of a unique constraint (e.g. trip_members(trip_id, user_id)) are skipped.
--
-- "if not exists" keeps this safe to run on databases that were created by hand.

-- per-user lists: my trips, my expenses, my notifications, ...
create index if not exists idx_trips_user              on trips (user_id);
create index if not exists idx_trip_members_user       on trip_members (user_id);
create index if not exists idx_expenses_user           on expenses (user_id);
create index if not exists idx_expenses_trip           on expenses (trip_id);
create index if not exists idx_journal_entries_user    on journal_entries (user_id);
create index if not exists idx_bookings_user           on bookings (user_id);
create index if not exists idx_device_tokens_user      on device_tokens (user_id);
-- newest first is how the notification list is read
create index if not exists idx_notifications_user_time on notifications (user_id, created_at desc);

-- children loaded with their parent (batch fetching: "where parent_id in (...)")
create index if not exists idx_activities_day                on activities (day_id);
create index if not exists idx_journal_photos_entry          on journal_photos (entry_id);
create index if not exists idx_destination_gallery_dest      on destination_gallery (destination_id);
create index if not exists idx_destination_highlights_dest   on destination_highlights (destination_id);
create index if not exists idx_attractions_destination       on attractions (destination_id);
create index if not exists idx_reviews_destination           on reviews (destination_id);
create index if not exists idx_hotels_destination            on hotels (destination_id);
create index if not exists idx_hotel_amenities_hotel         on hotel_amenities (hotel_id);
create index if not exists idx_hotel_images_hotel            on hotel_images (hotel_id);
