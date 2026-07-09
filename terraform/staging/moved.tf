moved {
  from = aws_iam_role.lambda_role
  to   = module.ecr_lifecycle.aws_iam_role.lambda_role
}

moved {
  from = aws_iam_role_policy_attachment.lambda_basic_execution
  to   = module.ecr_lifecycle.aws_iam_role_policy_attachment.lambda_basic_execution
}

moved {
  from = aws_iam_role_policy.ecr_permissions
  to   = module.ecr_lifecycle.aws_iam_role_policy.ecr_permissions
}

moved {
  from = aws_lambda_function.ecr_lifecycle
  to   = module.ecr_lifecycle.aws_lambda_function.ecr_lifecycle
}

moved {
  from = aws_cloudwatch_event_rule.daily_trigger
  to   = module.ecr_lifecycle.aws_cloudwatch_event_rule.daily_trigger
}

moved {
  from = aws_cloudwatch_event_target.lambda_target
  to   = module.ecr_lifecycle.aws_cloudwatch_event_target.lambda_target
}

moved {
  from = aws_lambda_permission.allow_eventbridge
  to   = module.ecr_lifecycle.aws_lambda_permission.allow_eventbridge
}
