#!/usr/bin/env python3
import aws_cdk as cdk
from ecr_lifecycle_stack import EcrLifecycleStack

app = cdk.App()
EcrLifecycleStack(app, "EcrLifecycleStack")
app.synth()
