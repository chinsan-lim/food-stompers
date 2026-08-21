-- supabase/migrations/0006_food_logs_source_fdc.sql

-- Nutritionix (the original food-search provider) discontinued its free
-- tier; the app now searches USDA FoodData Central instead. Existing rows
-- tagged 'nutritionix' are relabeled 'fdc' so the source column keeps
-- describing where a lookup actually came from, not a defunct provider.
update public.food_logs set source = 'fdc' where source = 'nutritionix';

alter table public.food_logs drop constraint food_logs_source_check;
alter table public.food_logs add constraint food_logs_source_check
  check (source in ('fdc', 'manual'));
