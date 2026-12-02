-- 00_setup.sql
-- create the schemas for the project
-- staging   = raw data loaded as is (everything as text)
-- core      = cleaned data + star schema (fact and dimension tables)
-- analytics = views used for analysis and power bi

create schema if not exists staging;
create schema if not exists core;
create schema if not exists analytics;
