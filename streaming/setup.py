"""Packages the pipeline modules for the Dataflow workers (run.sh passes --setup_file)."""
from setuptools import setup

setup(name="fraudflow-streaming", version="3.0", py_modules=["limpeza", "pontuacao"])
