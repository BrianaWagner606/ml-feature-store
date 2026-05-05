output "alb_dns_name"       { value = aws_lb.main.dns_name }
output "ecr_url"            { value = aws_ecr_repository.app.repository_url }
output "data_bucket"        { value = aws_s3_bucket.data.id }
output "glue_profile_job"   { value = aws_glue_job.customer_profile.name }
output "glue_activity_job"  { value = aws_glue_job.customer_activity.name }
output "athena_workgroup"   { value = aws_athena_workgroup.feature_store.name }
output "ecs_cluster"        { value = aws_ecs_cluster.main.name }
